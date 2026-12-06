setx PGCLIENTENCODING UTF8

CREATE EXTENSION IF NOT EXISTS btree_gist;

DROP TABLE IF EXISTS log_reserva CASCADE;
DROP TABLE IF EXISTS reserva CASCADE;
DROP TABLE IF EXISTS sala_recurso CASCADE;
DROP TABLE IF EXISTS recurso CASCADE;
DROP TABLE IF EXISTS sala CASCADE;
DROP TABLE IF EXISTS usuario CASCADE;
DROP TYPE IF EXISTS status_reserva_enum CASCADE;
DROP DOMAIN IF EXISTS tipo_usuario_dom CASCADE;
DROP DOMAIN IF EXISTS email_dom CASCADE;

CREATE DOMAIN email_dom AS VARCHAR(120)
    CHECK (VALUE ~* '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$');

CREATE DOMAIN tipo_usuario_dom AS VARCHAR(20)
    CHECK (VALUE IN ('ALUNO', 'PROFESSOR', 'TECNICO'));

CREATE TYPE status_reserva_enum AS ENUM ('ATIVA', 'CANCELADA');

CREATE TABLE usuario (
    usuario_id   SERIAL PRIMARY KEY,
    nome         VARCHAR(100) NOT NULL,
    email        email_dom NOT NULL UNIQUE,
    matricula    VARCHAR(20) NOT NULL UNIQUE,
    tipo_usuario tipo_usuario_dom NOT NULL DEFAULT 'ALUNO',
    ativo        BOOLEAN NOT NULL DEFAULT TRUE,
    criado_em    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE sala (
    sala_id    SERIAL PRIMARY KEY,
    codigo     VARCHAR(20) NOT NULL UNIQUE,
    nome       VARCHAR(100) NOT NULL,
    bloco      VARCHAR(30) NOT NULL,
    capacidade INTEGER NOT NULL CHECK (capacidade > 0 AND capacidade <= 500),
    tipo_sala  VARCHAR(30) NOT NULL CHECK (tipo_sala IN ('SALA_AULA', 'LABORATORIO', 'AUDITORIO')),
    ativa      BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE recurso (
    recurso_id SERIAL PRIMARY KEY,
    nome       VARCHAR(80) NOT NULL UNIQUE,
    descricao  TEXT
);

CREATE TABLE sala_recurso (
    sala_id    INTEGER NOT NULL REFERENCES sala(sala_id) ON DELETE CASCADE,
    recurso_id INTEGER NOT NULL REFERENCES recurso(recurso_id) ON DELETE CASCADE,
    quantidade INTEGER NOT NULL DEFAULT 1 CHECK (quantidade > 0),
    PRIMARY KEY (sala_id, recurso_id)
);

CREATE TABLE reserva (
    reserva_id        SERIAL PRIMARY KEY,
    sala_id           INTEGER NOT NULL REFERENCES sala(sala_id) ON DELETE RESTRICT,
    usuario_id        INTEGER NOT NULL REFERENCES usuario(usuario_id) ON DELETE RESTRICT,
    periodo           TSTZRANGE NOT NULL,
    qtd_participantes INTEGER NOT NULL CHECK (qtd_participantes > 0),
    finalidade        VARCHAR(200) NOT NULL,
    status            status_reserva_enum NOT NULL DEFAULT 'ATIVA',
    criado_em         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    atualizado_em     TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    -- Intervalo finito e semiaberto [inicio, fim)
    CONSTRAINT chk_periodo_valido CHECK (
        NOT isempty(periodo)
        AND NOT lower_inf(periodo)
        AND NOT upper_inf(periodo)
        AND lower_inc(periodo)
        AND NOT upper_inc(periodo)
        AND upper(periodo) > lower(periodo)
    ),

    CONSTRAINT excl_sem_conflito_sala EXCLUDE USING gist (
        sala_id WITH =,
        periodo WITH &&
    ) WHERE (status = 'ATIVA')
);

CREATE TABLE log_reserva (
    log_id          BIGSERIAL PRIMARY KEY,
    reserva_id      INTEGER NOT NULL REFERENCES reserva(reserva_id) ON DELETE RESTRICT,
    operacao        VARCHAR(20) NOT NULL CHECK (operacao IN ('INSERCAO', 'ALTERACAO', 'CANCELAMENTO')),
    status_anterior status_reserva_enum,
    status_novo     status_reserva_enum NOT NULL,
    usuario_banco   NAME NOT NULL DEFAULT SESSION_USER,
    detalhes        TEXT,
    registrado_em   TIMESTAMPTZ NOT NULL DEFAULT NOW()
);