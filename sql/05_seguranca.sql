setx PGCLIENTENCODING UTF8

-- Criação da role da aplicação
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_reservas') THEN
        CREATE ROLE app_reservas LOGIN PASSWORD 'app_reservas_123';
    END IF;
END
$$;

REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM app_reservas;

-- Permissões restritas (apenas views e functions)
GRANT USAGE ON SCHEMA public TO app_reservas;

GRANT SELECT ON v_agenda_dia TO app_reservas;
GRANT SELECT ON v_reservas_usuario TO app_reservas;
GRANT SELECT ON mv_ocupacao_mensal TO app_reservas;

GRANT EXECUTE ON FUNCTION criar_reserva(INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, INTEGER, VARCHAR) TO app_reservas;
GRANT EXECUTE ON FUNCTION cancelar_reserva(INTEGER, INTEGER) TO app_reservas;
GRANT EXECUTE ON FUNCTION taxa_ocupacao(INTEGER, DATE) TO app_reservas;