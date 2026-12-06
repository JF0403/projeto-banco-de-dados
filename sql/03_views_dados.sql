setx PGCLIENTENCODING UTF8

INSERT INTO recurso (nome, descricao) VALUES
    ('Projetor Multimídia', 'Projetor Full HD HDMI fixo no teto'),
    ('Ar-Condicionado', 'Climatização split 24.000 BTUs'),
    ('Computadores Desktop', 'Estações de trabalho com Linux/Windows e IDEs'),
    ('Quadro Branco', 'Quadro branco magnético de 3 metros'),
    ('Sistema de Som', 'Caixas acústicas e microfone sem fio'),
    ('Lousa Interativa', 'Tela touch 75 polegadas para apresentações');

INSERT INTO sala (codigo, nome, bloco, capacidade, tipo_sala, ativa) VALUES
    ('CI-101', 'Sala de Aula 101', 'Bloco A', 45, 'SALA_AULA', TRUE),
    ('CI-102', 'Sala de Aula 102', 'Bloco A', 45, 'SALA_AULA', TRUE),
    ('CI-103', 'Sala de Aula 103', 'Bloco A', 60, 'SALA_AULA', TRUE),
    ('CI-104', 'Sala de Aula 104', 'Bloco A', 35, 'SALA_AULA', TRUE),
    ('CI-201', 'Sala de Aula 201', 'Bloco B', 50, 'SALA_AULA', TRUE),
    ('CI-202', 'Sala de Aula 202', 'Bloco B', 50, 'SALA_AULA', TRUE),
    ('LAB-01', 'Laboratório de Programação I', 'Bloco C', 30, 'LABORATORIO', TRUE),
    ('LAB-02', 'Laboratório de Programação II', 'Bloco C', 30, 'LABORATORIO', TRUE),
    ('LAB-03', 'Laboratório de Banco de Dados', 'Bloco C', 25, 'LABORATORIO', TRUE),
    ('LAB-04', 'Laboratório de Redes e SO', 'Bloco C', 25, 'LABORATORIO', TRUE),
    ('LAB-05', 'Laboratório de Visão Computacional', 'Bloco D', 20, 'LABORATORIO', TRUE),
    ('LAB-06', 'Laboratório de Hardware', 'Bloco D', 20, 'LABORATORIO', TRUE),
    ('AUD-01', 'Auditório Principal', 'Bloco Central', 180, 'AUDITORIO', TRUE),
    ('AUD-02', 'Mini-Auditório', 'Bloco Central', 90, 'AUDITORIO', TRUE),
    ('CI-301', 'Sala em Manutenção', 'Bloco A', 30, 'SALA_AULA', FALSE);

INSERT INTO sala_recurso (sala_id, recurso_id, quantidade)
SELECT s.sala_id, r.recurso_id,
       CASE
           WHEN r.nome = 'Computadores Desktop' THEN s.capacidade
           WHEN r.nome = 'Ar-Condicionado' THEN 2
           ELSE 1
       END
FROM sala s
CROSS JOIN recurso r
WHERE (s.tipo_sala = 'LABORATORIO' AND r.recurso_id IN (1, 2, 3, 4))
   OR (s.tipo_sala = 'SALA_AULA'   AND r.recurso_id IN (1, 2, 4))
   OR (s.tipo_sala = 'AUDITORIO'   AND r.recurso_id IN (1, 2, 5, 6));

INSERT INTO usuario (nome, email, matricula, tipo_usuario, ativo)
SELECT
    'Usuário Teste ' || gs,
    'usuario' || gs || '@academico.ufpb.br',
    '2026' || LPAD(gs::TEXT, 6, '0'),
    CASE
        WHEN gs % 10 = 0 THEN 'PROFESSOR'
        WHEN gs % 15 = 0 THEN 'TECNICO'
        ELSE 'ALUNO'
    END,
    TRUE
FROM generate_series(1, 500) AS gs;

-- Carga de 12.000 reservas históricas sem sobreposição
INSERT INTO reserva (sala_id, usuario_id, periodo, qtd_participantes, finalidade, status)
SELECT
    sala_at.sala_id,
    1 + floor(random() * 500)::INTEGER AS usuario_id,
    tstzrange(
        slot_inicio,
        slot_inicio + (CASE WHEN random() < 0.7 THEN INTERVAL '2 hours' ELSE INTERVAL '1 hour' END),
        '[)'
    ) AS periodo,
    1 + floor(random() * sala_at.capacidade)::INTEGER AS qtd_participantes,
    (ARRAY[
        'Aula prática de laboratório',
        'Monitoria de disciplinas',
        'Reunião de grupo de pesquisa',
        'Estudo em grupo para provas',
        'Minicurso de extensão',
        'Apresentação de seminário'
    ])[1 + floor(random() * 6)::INTEGER] AS finalidade,
    CASE WHEN random() < 0.85 THEN 'ATIVA'::status_reserva_enum ELSE 'CANCELADA'::status_reserva_enum END
FROM (
    SELECT
        gs,
        ((gs - 1) % 14) + 1 AS sala_num,
        (
            date_trunc('day', NOW())
            - (((gs - 1) / 70) + 1) * INTERVAL '1 day'
            + (ARRAY[
                INTERVAL '08 hours',
                INTERVAL '10 hours',
                INTERVAL '14 hours',
                INTERVAL '16 hours',
                INTERVAL '19 hours'
            ])[(((gs - 1) / 14) % 5) + 1]
        ) AS slot_inicio
    FROM generate_series(1, 12000) AS gs
) grade
JOIN sala sala_at ON sala_at.sala_id = grade.sala_num;

-- Reservas futuras iniciais
SELECT criar_reserva(1, 1, date_trunc('day', NOW()) + INTERVAL '1 day 08:00', date_trunc('day', NOW()) + INTERVAL '1 day 10:00', 20, 'Aula de Banco de Dados');
SELECT criar_reserva(1, 2, date_trunc('day', NOW()) + INTERVAL '1 day 14:00', date_trunc('day', NOW()) + INTERVAL '1 day 16:00', 15, 'Monitoria SQL');
SELECT criar_reserva(7, 1, date_trunc('day', NOW()) + INTERVAL '1 day 10:00', date_trunc('day', NOW()) + INTERVAL '1 day 12:00', 25, 'Prática PostgreSQL');
SELECT criar_reserva(9, 3, date_trunc('day', NOW()) + INTERVAL '2 days 09:00', date_trunc('day', NOW()) + INTERVAL '2 days 11:00', 18, 'Oficina de Índices');

CREATE OR REPLACE VIEW v_agenda_dia AS
SELECT
    r.reserva_id,
    s.sala_id,
    s.codigo AS codigo_sala,
    s.nome AS nome_sala,
    s.bloco,
    lower(r.periodo)::DATE AS data_reserva,
    lower(r.periodo) AS inicio,
    upper(r.periodo) AS fim,
    ROUND(EXTRACT(EPOCH FROM (upper(r.periodo) - lower(r.periodo))) / 3600.0, 2) AS duracao_horas,
    u.usuario_id,
    u.nome AS responsavel,
    u.tipo_usuario,
    r.qtd_participantes,
    s.capacidade AS capacidade_sala,
    r.finalidade,
    r.status
FROM reserva r
JOIN sala s ON s.sala_id = r.sala_id
JOIN usuario u ON u.usuario_id = r.usuario_id
WHERE r.status = 'ATIVA';

CREATE OR REPLACE VIEW v_reservas_usuario AS
SELECT
    u.usuario_id,
    u.nome AS usuario_nome,
    u.matricula,
    u.tipo_usuario,
    r.reserva_id,
    s.codigo AS codigo_sala,
    s.nome AS nome_sala,
    lower(r.periodo) AS inicio,
    upper(r.periodo) AS fim,
    r.qtd_participantes,
    r.finalidade,
    r.status,
    (upper(r.periodo) > NOW() AND r.status = 'ATIVA') AS is_futura_ativa
FROM usuario u
JOIN reserva r ON r.usuario_id = u.usuario_id
JOIN sala s ON s.sala_id = r.sala_id;

DROP MATERIALIZED VIEW IF EXISTS mv_ocupacao_mensal;
CREATE MATERIALIZED VIEW mv_ocupacao_mensal AS
SELECT
    s.sala_id,
    s.codigo AS codigo_sala,
    s.nome AS nome_sala,
    s.bloco,
    s.tipo_sala,
    m.mes::DATE AS mes_referencia,
    TO_CHAR(m.mes, 'YYYY-MM') AS ano_mes,
    COUNT(r.reserva_id) FILTER (WHERE r.status = 'ATIVA') AS total_reservas_ativas,
    COUNT(r.reserva_id) FILTER (WHERE r.status = 'CANCELADA') AS total_cancelamentos,
    COALESCE(
        ROUND(
            SUM(EXTRACT(EPOCH FROM (upper(r.periodo) - lower(r.periodo))) / 3600.0)
            FILTER (WHERE r.status = 'ATIVA'),
            2
        ),
        0
    ) AS horas_reservadas,
    taxa_ocupacao(s.sala_id, m.mes::DATE) AS taxa_ocupacao_pct
FROM sala s
CROSS JOIN (
    SELECT DISTINCT date_trunc('month', lower(periodo)) AS mes
    FROM reserva
) m
LEFT JOIN reserva r
    ON r.sala_id = s.sala_id
   AND date_trunc('month', lower(r.periodo)) = m.mes
WHERE s.ativa = TRUE
GROUP BY s.sala_id, s.codigo, s.nome, s.bloco, s.tipo_sala, m.mes
ORDER BY m.mes DESC, s.codigo ASC;

CREATE UNIQUE INDEX idx_mv_ocupacao_sala_mes
    ON mv_ocupacao_mensal (sala_id, mes_referencia);