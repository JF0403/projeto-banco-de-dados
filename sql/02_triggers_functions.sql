setx PGCLIENTENCODING UTF8

CREATE OR REPLACE FUNCTION fn_validar_regra_reserva()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_capacidade      INTEGER;
    v_sala_ativa      BOOLEAN;
    v_usuario_ativo   BOOLEAN;
    v_duracao         INTERVAL;
    v_reservas_ativas INTEGER;
    v_eh_futura       BOOLEAN;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        NEW.atualizado_em := NOW();
    END IF;

    IF NEW.status = 'ATIVA' THEN
        v_eh_futura := upper(NEW.periodo) > NOW();

        -- Trava o usuário para evitar concorrência no limite de 3 reservas
        IF v_eh_futura THEN
            SELECT ativo INTO v_usuario_ativo
            FROM usuario
            WHERE usuario_id = NEW.usuario_id
            FOR UPDATE;
        ELSE
            SELECT ativo INTO v_usuario_ativo
            FROM usuario
            WHERE usuario_id = NEW.usuario_id;
        END IF;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Usuário ID % não encontrado.', NEW.usuario_id;
        END IF;

        IF NOT v_usuario_ativo THEN
            RAISE EXCEPTION 'Usuário ID % está inativo e não pode realizar reservas.', NEW.usuario_id;
        END IF;

        SELECT capacidade, ativa INTO v_capacidade, v_sala_ativa
        FROM sala
        WHERE sala_id = NEW.sala_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Sala ID % não encontrada.', NEW.sala_id;
        END IF;

        IF NOT v_sala_ativa THEN
            RAISE EXCEPTION 'A sala ID % está inativa para reservas.', NEW.sala_id;
        END IF;

        IF NEW.qtd_participantes > v_capacidade THEN
            RAISE EXCEPTION 'Capacidade excedida: a sala comporta no máximo % pessoas (solicitado: %).',
                v_capacidade, NEW.qtd_participantes;
        END IF;

        v_duracao := upper(NEW.periodo) - lower(NEW.periodo);

        IF v_duracao < INTERVAL '30 minutes' THEN
            RAISE EXCEPTION 'Duração inválida: a reserva deve ter no mínimo 30 minutos.';
        END IF;

        IF v_duracao > INTERVAL '4 hours' THEN
            RAISE EXCEPTION 'Duração máxima excedida: uma reserva pode durar no máximo 4 horas.';
        END IF;

        IF v_eh_futura THEN
            SELECT COUNT(*) INTO v_reservas_ativas
            FROM reserva
            WHERE usuario_id = NEW.usuario_id
              AND status = 'ATIVA'
              AND upper(periodo) > NOW()
              AND (TG_OP = 'INSERT' OR reserva_id <> NEW.reserva_id);

            IF v_reservas_ativas >= 3 THEN
                RAISE EXCEPTION 'Limite atingido: o usuário já possui 3 reservas ativas futuras.';
            END IF;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validar_regra_reserva ON reserva;
CREATE TRIGGER trg_validar_regra_reserva
BEFORE INSERT OR UPDATE ON reserva
FOR EACH ROW
EXECUTE FUNCTION fn_validar_regra_reserva();


CREATE OR REPLACE FUNCTION fn_auditoria_reserva()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_operacao VARCHAR(20);
    v_detalhes TEXT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_operacao := 'INSERCAO';
        v_detalhes := format(
            'Reserva criada para sala_id=%s, usuario_id=%s, periodo=%s, participantes=%s',
            NEW.sala_id, NEW.usuario_id, NEW.periodo, NEW.qtd_participantes
        );

        INSERT INTO log_reserva (
            reserva_id, operacao, status_anterior, status_novo, usuario_banco, detalhes
        ) VALUES (
            NEW.reserva_id, v_operacao, NULL, NEW.status, SESSION_USER, v_detalhes
        );

    ELSIF TG_OP = 'UPDATE' THEN
        IF OLD.status = 'ATIVA' AND NEW.status = 'CANCELADA' THEN
            v_operacao := 'CANCELAMENTO';
            v_detalhes := format(
                'Reserva cancelada (sala_id=%s, usuario_id=%s, periodo=%s)',
                NEW.sala_id, NEW.usuario_id, NEW.periodo
            );
        ELSE
            v_operacao := 'ALTERACAO';
            v_detalhes := format(
                'Reserva alterada de periodo=%s para periodo=%s (participantes: %s -> %s)',
                OLD.periodo, NEW.periodo, OLD.qtd_participantes, NEW.qtd_participantes
            );
        END IF;

        INSERT INTO log_reserva (
            reserva_id, operacao, status_anterior, status_novo, usuario_banco, detalhes
        ) VALUES (
            NEW.reserva_id, v_operacao, OLD.status, NEW.status, SESSION_USER, v_detalhes
        );
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_auditoria_reserva ON reserva;
CREATE TRIGGER trg_auditoria_reserva
AFTER INSERT OR UPDATE ON reserva
FOR EACH ROW
EXECUTE FUNCTION fn_auditoria_reserva();


CREATE OR REPLACE FUNCTION criar_reserva(
    p_sala_id           INTEGER,
    p_usuario_id        INTEGER,
    p_inicio            TIMESTAMPTZ,
    p_fim               TIMESTAMPTZ,
    p_qtd_participantes INTEGER,
    p_finalidade        VARCHAR
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_reserva_id INTEGER;
    v_periodo    TSTZRANGE;
BEGIN
    IF p_inicio IS NULL OR p_fim IS NULL OR p_fim <= p_inicio THEN
        RAISE EXCEPTION 'Intervalo de horário inválido: a data/hora final deve ser maior que a inicial.';
    END IF;

    IF p_inicio < NOW() - INTERVAL '5 minutes' THEN
        RAISE EXCEPTION 'Não é permitido criar reservas no passado.';
    END IF;

    IF p_finalidade IS NULL OR btrim(p_finalidade) = '' THEN
        RAISE EXCEPTION 'A finalidade da reserva é obrigatória.';
    END IF;

    v_periodo := tstzrange(p_inicio, p_fim, '[)');

    INSERT INTO reserva (
        sala_id, usuario_id, periodo, qtd_participantes, finalidade, status
    ) VALUES (
        p_sala_id, p_usuario_id, v_periodo, p_qtd_participantes, btrim(p_finalidade), 'ATIVA'
    )
    RETURNING reserva_id INTO v_reserva_id;

    RETURN v_reserva_id;

EXCEPTION
    WHEN exclusion_violation THEN
        RAISE EXCEPTION 'Conflito de horário: a sala % já possui uma reserva ativa sobreposta ao período informado.', p_sala_id;
END;
$$;


CREATE OR REPLACE FUNCTION cancelar_reserva(
    p_reserva_id INTEGER,
    p_usuario_id INTEGER
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_status     status_reserva_enum;
    v_titular_id INTEGER;
    v_periodo    TSTZRANGE;
BEGIN
    SELECT status, usuario_id, periodo
    INTO v_status, v_titular_id, v_periodo
    FROM reserva
    WHERE reserva_id = p_reserva_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reserva ID % não encontrada.', p_reserva_id;
    END IF;

    IF v_titular_id <> p_usuario_id THEN
        RAISE EXCEPTION 'Acesso negado: apenas o usuário que criou a reserva pode cancelá-la.';
    END IF;

    IF v_status <> 'ATIVA' THEN
        RAISE EXCEPTION 'A reserva ID % já se encontra cancelada.', p_reserva_id;
    END IF;
   
    IF lower(v_periodo) <= NOW() THEN
        RAISE EXCEPTION 'Não é permitido cancelar uma reserva que já iniciou ou já ocorreu.';
    END IF;

    UPDATE reserva
    SET status = 'CANCELADA'
    WHERE reserva_id = p_reserva_id;

    RETURN TRUE;
END;
$$;


CREATE OR REPLACE FUNCTION taxa_ocupacao(
    p_sala_id INTEGER,
    p_mes     DATE
)
RETURNS NUMERIC(5,2)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_inicio_mes        TIMESTAMPTZ;
    v_fim_mes           TIMESTAMPTZ;
    v_dias_mes          INTEGER;
    v_horas_disponiveis NUMERIC;
    v_horas_reservadas  NUMERIC;
    v_taxa              NUMERIC(5,2);
BEGIN
    PERFORM 1 FROM sala WHERE sala_id = p_sala_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sala ID % não encontrada.', p_sala_id;
    END IF;

    v_inicio_mes := date_trunc('month', p_mes)::TIMESTAMPTZ;
    v_fim_mes    := (date_trunc('month', p_mes) + INTERVAL '1 month')::TIMESTAMPTZ;
    v_dias_mes   := EXTRACT(DAY FROM (v_fim_mes - INTERVAL '1 day'))::INTEGER;
    v_horas_disponiveis := v_dias_mes * 14.0;

    SELECT COALESCE(
        SUM(
            EXTRACT(EPOCH FROM (
                upper(periodo * tstzrange(v_inicio_mes, v_fim_mes, '[)')) -
                lower(periodo * tstzrange(v_inicio_mes, v_fim_mes, '[)'))
            )) / 3600.0
        ),
        0
    )
    INTO v_horas_reservadas
    FROM reserva
    WHERE sala_id = p_sala_id
      AND status = 'ATIVA'
      AND periodo && tstzrange(v_inicio_mes, v_fim_mes, '[)');

    v_taxa := ROUND((v_horas_reservadas / v_horas_disponiveis) * 100.0, 2);

    RETURN LEAST(v_taxa, 100.00);
END;
$$;