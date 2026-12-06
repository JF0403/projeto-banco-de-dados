setx PGCLIENTENCODING UTF8

ANALYZE reserva;

\echo '=== TESTE 1 (ANTES): Reservas ativas de um usuario ==='
EXPLAIN (ANALYZE, BUFFERS)
SELECT reserva_id, codigo_sala, inicio, fim, finalidade
FROM v_reservas_usuario
WHERE usuario_id = 42
  AND status = 'ATIVA';

\echo '=== TESTE 2 (ANTES): Reservas canceladas nos ultimos 7 dias ==='
EXPLAIN (ANALYZE, BUFFERS)
SELECT reserva_id, sala_id, usuario_id, lower(periodo) AS inicio, finalidade
FROM reserva
WHERE status = 'CANCELADA'
  AND lower(periodo) >= NOW() - INTERVAL '7 days';

-- Índice composto por usuário e status
CREATE INDEX idx_reserva_usuario_status
    ON reserva (usuario_id, status);

-- Índice por status e início do período
CREATE INDEX idx_reserva_status_inicio
    ON reserva (status, lower(periodo));

ANALYZE reserva;

\echo '=== TESTE 1 (DEPOIS): Reservas ativas de um usuario ==='
EXPLAIN (ANALYZE, BUFFERS)
SELECT reserva_id, codigo_sala, inicio, fim, finalidade
FROM v_reservas_usuario
WHERE usuario_id = 42
  AND status = 'ATIVA';

\echo '=== TESTE 2 (DEPOIS): Reservas canceladas nos ultimos 7 dias ==='
EXPLAIN (ANALYZE, BUFFERS)
SELECT reserva_id, sala_id, usuario_id, lower(periodo) AS inicio, finalidade
FROM reserva
WHERE status = 'CANCELADA'
  AND lower(periodo) >= NOW() - INTERVAL '7 days';

-- 1. Salas com mais de 700 reservas ativas e média de participantes
\echo '=== CONSULTA 1: Salas mais demandadas ==='
SELECT
    s.codigo,
    s.nome,
    s.tipo_sala,
    COUNT(r.reserva_id) AS total_reservas_ativas,
    ROUND(AVG(r.qtd_participantes), 1) AS media_participantes,
    s.capacidade
FROM sala s
JOIN reserva r ON r.sala_id = s.sala_id
WHERE r.status = 'ATIVA'
GROUP BY s.sala_id, s.codigo, s.nome, s.tipo_sala, s.capacidade
HAVING COUNT(r.reserva_id) > 700
ORDER BY total_reservas_ativas DESC;

-- 2. Usuários com total de reservas ativas acima da média geral
\echo '=== CONSULTA 2: Usuarios acima da media ==='
SELECT
    u.usuario_id,
    u.nome,
    u.tipo_usuario,
    COUNT(r.reserva_id) AS qtd_reservas
FROM usuario u
JOIN reserva r ON r.usuario_id = u.usuario_id
WHERE r.status = 'ATIVA'
GROUP BY u.usuario_id, u.nome, u.tipo_usuario
HAVING COUNT(r.reserva_id) > (
    SELECT AVG(contagem)
    FROM (
        SELECT COUNT(*) AS contagem
        FROM reserva
        WHERE status = 'ATIVA'
        GROUP BY usuario_id
    ) sub
)
ORDER BY qtd_reservas DESC
LIMIT 15;

-- 3. Taxa de cancelamento por tipo de sala nos últimos 90 dias
\echo '=== CONSULTA 3: Taxa de cancelamento por tipo de sala ==='
WITH resumo_90d AS (
    SELECT
        s.tipo_sala,
        COUNT(*) AS total_geral,
        COUNT(*) FILTER (WHERE r.status = 'CANCELADA') AS total_canceladas
    FROM reserva r
    JOIN sala s ON s.sala_id = r.sala_id
    WHERE lower(r.periodo) >= NOW() - INTERVAL '90 days'
    GROUP BY s.tipo_sala
)
SELECT
    tipo_sala,
    total_geral,
    total_canceladas,
    ROUND((total_canceladas::NUMERIC / NULLIF(total_geral, 0)) * 100, 2) AS pct_cancelamento
FROM resumo_90d
ORDER BY pct_cancelamento DESC;

-- 4. Ranking de horas reservadas por sala dentro de cada bloco
\echo '=== CONSULTA 4: Ranking de horas por bloco ==='
WITH horas_por_sala AS (
    SELECT
        s.bloco,
        s.codigo,
        s.nome,
        ROUND(SUM(EXTRACT(EPOCH FROM (upper(r.periodo) - lower(r.periodo))) / 3600.0), 2) AS total_horas
    FROM sala s
    JOIN reserva r ON r.sala_id = s.sala_id
    WHERE r.status = 'ATIVA'
    GROUP BY s.bloco, s.codigo, s.nome
)
SELECT
    bloco,
    codigo,
    nome,
    total_horas,
    RANK() OVER (PARTITION BY bloco ORDER BY total_horas DESC) AS posicao_no_bloco
FROM horas_por_sala
ORDER BY bloco, posicao_no_bloco;

-- 5. Demanda de reservas ativas por recurso das salas
\echo '=== CONSULTA 5: Demanda por recurso das salas ==='
SELECT
    rec.nome AS recurso,
    COUNT(DISTINCT sr.sala_id) AS qtd_salas_com_recurso,
    COUNT(r.reserva_id) AS reservas_ativas_utilizando
FROM recurso rec
JOIN sala_recurso sr ON sr.recurso_id = rec.recurso_id
JOIN reserva r ON r.sala_id = sr.sala_id
WHERE r.status = 'ATIVA'
GROUP BY rec.recurso_id, rec.nome
ORDER BY reservas_ativas_utilizando DESC;