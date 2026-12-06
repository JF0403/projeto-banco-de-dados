# Sistema de Reserva de Salas e Laboratórios (PostgreSQL + Python)

Aplicação CLI mínima em Python (`psycopg` puro, sem ORM) atuando apenas como interface para regras de negócio, validações, auditoria, concorrência e segurança implementadas integralmente no **PostgreSQL 18**.

## Estrutura do Repositório

- `sql/01_schema.sql` — Extensão `btree_gist`, `DOMAIN`s, `ENUM`, 6 tabelas, constraints e `EXCLUDE USING gist`.
- `sql/02_triggers_functions.sql` — Triggers de validação e auditoria + functions `criar_reserva`, `cancelar_reserva` e `taxa_ocupacao`.
- `sql/03_views_dados.sql` — Carga inicial (salas, usuários, recursos), 12.000+ reservas com `generate_series()`/`random()`, views e materialized view.
- `sql/04_consultas_indices.sql` — `EXPLAIN (ANALYZE, BUFFERS)` antes/depois de 2 índices + 5 consultas analíticas.
- `sql/05_seguranca.sql` — Criação da role restrita `app_reservas` e revogação de acessos diretos às tabelas.
- `app.py` — Interface CLI em Python com as 4 funcionalidades exigidas.
- `evidencia_explain_consultas.txt` — Saída bruta dos planos de execução e consultas analíticas.

---

## 1. Modelagem, 3FN e Regras de `ON DELETE`

### Modelo Conceitual

![Modelo Conceitual](docs/modelo_er.png)

```mermaid
erDiagram
    USUARIO ||--o{ RESERVA : realiza
    SALA ||--o{ RESERVA : recebe
    SALA }o--o{ RECURSO : possui
    RESERVA ||--|{ LOG_RESERVA : gera
```

### Modelo Lógico

![Modelo Lógico](docs/modelo_relacional.png)

```mermaid
erDiagram
    usuario {
        SERIAL usuario_id PK
        VARCHAR nome
        email_dom email UK
        VARCHAR matricula UK
        tipo_usuario_dom tipo_usuario
        BOOLEAN ativo
        TIMESTAMPTZ criado_em
    }

    sala {
        SERIAL sala_id PK
        VARCHAR codigo UK
        VARCHAR nome
        VARCHAR bloco
        INTEGER capacidade
        VARCHAR tipo_sala
        BOOLEAN ativa
    }

    recurso {
        SERIAL recurso_id PK
        VARCHAR nome UK
        TEXT descricao
    }

    sala_recurso {
        INTEGER sala_id PK, FK
        INTEGER recurso_id PK, FK
        INTEGER quantidade
    }

    reserva {
        SERIAL reserva_id PK
        INTEGER sala_id FK
        INTEGER usuario_id FK
        TSTZRANGE periodo
        INTEGER qtd_participantes
        VARCHAR finalidade
        status_reserva_enum status
        TIMESTAMPTZ criado_em
        TIMESTAMPTZ atualizado_em
    }

    log_reserva {
        BIGSERIAL log_id PK
        INTEGER reserva_id FK
        VARCHAR operacao
        status_reserva_enum status_anterior
        status_reserva_enum status_novo
        NAME usuario_banco
        TEXT detalhes
        TIMESTAMPTZ registrado_em
    }

    usuario ||--o{ reserva : "usuario_id (ON DELETE RESTRICT)"
    sala ||--o{ reserva : "sala_id (ON DELETE RESTRICT)"
    sala ||--o{ sala_recurso : "sala_id (ON DELETE CASCADE)"
    recurso ||--o{ sala_recurso : "recurso_id (ON DELETE CASCADE)"
    reserva ||--|{ log_reserva : "reserva_id (ON DELETE RESTRICT)"
```

### Justificativa de Terceira Forma Normal (3FN)

- **1FN:** Todos os atributos são atômicos e todas as tabelas possuem chave primária. Os equipamentos das salas não ficam em listas multivaloradas, mas normalizados em `recurso` e `sala_recurso`.
- **2FN:** Não há dependências parciais. Na única tabela com PK composta (`sala_recurso`), `quantidade` depende integralmente de `(sala_id, recurso_id)`.
- **3FN:** Não há dependências transitivas entre atributos não-chave. Atributos de `usuario` e `sala` não se repetem em `reserva`, sendo referenciados exclusivamente por `usuario_id` e `sala_id`.

### Justificativa das Regras `ON DELETE`

- `sala_recurso` (`ON DELETE CASCADE`): a associação de inventário depende da existência da sala e do recurso.
- `reserva` (`ON DELETE RESTRICT`): impede remover salas ou usuários com histórico de reservas, preservando métricas de ocupação e auditoria (a desativação usa as flags `ativo`/`ativa`).
- `log_reserva` (`ON DELETE RESTRICT`): impede exclusão física de reservas já auditadas.

---

## 2. Regras de Negócio no Banco

- **Integridade declarativa:** `DOMAIN`s (`email_dom`, `tipo_usuario_dom`), `ENUM` (`status_reserva_enum`), `CHECK` de intervalo finito semiaberto `[início, fim)` e `EXCLUDE USING gist (sala_id WITH =, periodo WITH &&) WHERE (status = 'ATIVA')`.
- **Triggers:**
  - `trg_validar_regra_reserva` (`BEFORE INSERT OR UPDATE`): valida usuário/sala ativos, capacidade (`qtd_participantes <= sala.capacidade`), duração (30 min a 4 h) e limite máximo de 3 reservas ativas futuras por usuário (com `SELECT ... FOR UPDATE` na linha do usuário para evitar *race condition*).
  - `trg_auditoria_reserva` (`AFTER INSERT OR UPDATE`): grava em `log_reserva` toda inserção, alteração e cancelamento registrando `SESSION_USER`.
- **Functions (`SECURITY DEFINER`):** `criar_reserva(...)`, `cancelar_reserva(...)` e `taxa_ocupacao(sala, mes)` com tratamento via `RAISE EXCEPTION`.

---

## 3. Desempenho (`EXPLAIN ANALYZE`)

Foram criados dois índices B-Tree sobre a tabela `reserva` populada com **12.004 registros**:
1. `idx_reserva_usuario_status ON reserva (usuario_id, status)`
2. `idx_reserva_status_inicio ON reserva (status, lower(periodo))`

| Métrica | Teste 1 (Antes) | Teste 1 (Depois) | Teste 2 (Antes) | Teste 2 (Depois) |
| :--- | :--- | :--- | :--- | :--- |
| Plano em `reserva` | `Seq Scan` | `Bitmap Index Scan` + `Bitmap Heap Scan` | `Seq Scan` | `Bitmap Index Scan` + `Bitmap Heap Scan` |
| Linhas descartadas | 11.990 | 0 | 11.936 | 0 |
| Custo estimado | 380.51 | 84.59 | 449.57 | 140.85 |
| Páginas lidas (`Buffers`) | 182 | 20 | 178 | 10 |
| Tempo de execução | **1,096 ms** | **0,132 ms** (~8,3x) | **1,242 ms** | **0,077 ms** (~16,1x) |

---

## 4. Segurança e Concorrência

- **Role `app_reservas`:** possui apenas `SELECT` nas views (`v_agenda_dia`, `v_reservas_usuario`, `mv_ocupacao_mensal`) e `EXECUTE` nas 3 functions. Tentativas de `SELECT` ou `DELETE` direto em `reserva` retornam `ERRO: permissão negada para tabela reserva`.
- **Concorrência (2 sessões simultâneas):**
  1. Sessão A inicia `BEGIN;` e executa `criar_reserva` na sala `2` (`2026-12-09 10:00–12:00`) sem dar `COMMIT`.
  2. Sessão B inicia `BEGIN;` e tenta `criar_reserva` na sala `2` (`2026-12-09 11:00–13:00`), ficando bloqueada aguardando a resolução do lock do índice GiST.
  3. Sessão A executa `COMMIT;` (reserva `#12009` confirmada).
  4. Sessão B é desbloqueada imediatamente com `ERRO: Conflito de horário: a sala 2 já possui uma reserva ativa sobreposta ao período informado.` e encerra com `ROLLBACK;`.

---

## 5. Como Executar

```bat
chcp 65001
set PGCLIENTENCODING=UTF8
psql -U postgres -c "CREATE DATABASE sistema_reservas;"
psql -U postgres -d sistema_reservas -f sql/01_schema.sql
psql -U postgres -d sistema_reservas -f sql/02_triggers_functions.sql
psql -U postgres -d sistema_reservas -f sql/03_views_dados.sql
psql -U postgres -d sistema_reservas -f sql/04_consultas_indices.sql
psql -U postgres -d sistema_reservas -f sql/05_seguranca.sql
pip install "psycopg[binary]"
python app.py
```