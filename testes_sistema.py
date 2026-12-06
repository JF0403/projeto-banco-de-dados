import os
import time
import threading
import psycopg
from psycopg.errors import InsufficientPrivilege

APP_CONFIG = {
    "host": "localhost",
    "port": 5432,
    "dbname": "sistema_reservas",
    "user": "app_reservas",
    "password": "app_reservas_123",
}

PG_PASSWORD = os.getenv("PGPASSWORD") or input("Senha do superusuário postgres (para validar logs e limpar testes): ")
ADMIN_CONFIG = {
    "host": "localhost",
    "port": 5432,
    "dbname": "sistema_reservas",
    "user": "postgres",
    "password": PG_PASSWORD,
}

DATA_TESTE = "2027-05-10"
USER_A = 499
USER_B = 498
SALA_ATIVA = 1      # CI-101 (capacidade 45)
SALA_INATIVA = 15   # CI-999

passou = 0
falhou = 0
reservas_criadas = []


def registrar(nome: str, ok: bool, detalhe: str = ""):
    global passou, falhou
    status = "PASS" if ok else "FAIL"
    if ok:
        passou += 1
    else:
        falhou += 1
    sufixo = f" -> {detalhe}" if detalhe else ""
    print(f"[{status}] {nome}{sufixo}")


def esperar_erro(conn, nome: str, sql: str, params, trecho_esperado: str, tipo_exc=psycopg.Error):
    try:
        with conn.cursor() as cur:
            cur.execute(sql, params)
        conn.commit()
        registrar(nome, False, "Era esperado erro, mas a operação foi aceita.")
    except tipo_exc as e:
        conn.rollback()
        msg = e.diag.message_primary if getattr(e, "diag", None) and e.diag.message_primary else str(e)
        ok = trecho_esperado.lower() in msg.lower()
        registrar(nome, ok, msg if not ok else "")
    except Exception as e:
        conn.rollback()
        registrar(nome, False, f"Exceção inesperada ({type(e).__name__}): {e}")


def criar(conn, sala, usuario, h_ini, h_fim, qtd, fin):
    with conn.cursor() as cur:
        cur.execute(
            "SELECT criar_reserva(%s, %s, %s::TIMESTAMPTZ, %s::TIMESTAMPTZ, %s, %s);",
            (sala, usuario, f"{DATA_TESTE} {h_ini}", f"{DATA_TESTE} {h_fim}", qtd, fin),
        )
        rid = cur.fetchone()[0]
    conn.commit()
    reservas_criadas.append(rid)
    return rid


def limpar_testes():
    if not reservas_criadas:
        return
    with psycopg.connect(**ADMIN_CONFIG) as admin_conn:
        with admin_conn.cursor() as cur:
            cur.execute("DELETE FROM log_reserva WHERE reserva_id = ANY(%s);", (reservas_criadas,))
            cur.execute("DELETE FROM reserva WHERE reserva_id = ANY(%s);", (reservas_criadas,))
        admin_conn.commit()


def executar_bateria():
    print("\n=== INICIANDO BATERIA DE TESTES DO SISTEMA DE RESERVAS ===\n")
    conn = psycopg.connect(**APP_CONFIG)

    try:
        r1 = criar(conn, SALA_ATIVA, USER_A, "08:00", "10:00", 20, "Teste base 2h")
        registrar("01. Criar reserva válida (2h)", r1 > 0, f"ID #{r1}")

        r2 = criar(conn, SALA_ATIVA, USER_A, "10:00", "10:30", 10, "Teste borda colada + 30min")
        registrar("02. Reserva adjacente [) sem falso conflito + duração mínima 30min", r2 > 0, f"ID #{r2}")

        r3 = criar(conn, SALA_ATIVA, USER_A, "14:00", "18:00", 45, "Teste duração máxima 4h + lotação exata")
        registrar("03. Duração máxima exata (4h) e capacidade exata (45/45)", r3 > 0, f"ID #{r3}")

        sql_criar = "SELECT criar_reserva(%s, %s, %s::TIMESTAMPTZ, %s::TIMESTAMPTZ, %s, %s);"

        esperar_erro(
            conn, "04. Bloqueio de sobreposição parcial (EXCLUDE GiST)",
            sql_criar, (SALA_ATIVA, USER_B, f"{DATA_TESTE} 09:00", f"{DATA_TESTE} 11:00", 10, "Conflito"),
            "Conflito de horário",
        )
        esperar_erro(
            conn, "05. Bloqueio de sobreposição contida (EXCLUDE GiST)",
            sql_criar, (SALA_ATIVA, USER_B, f"{DATA_TESTE} 08:30", f"{DATA_TESTE} 09:30", 10, "Conflito"),
            "Conflito de horário",
        )
        esperar_erro(
            conn, "06. Bloqueio de reserva no passado",
            sql_criar, (SALA_ATIVA, USER_B, "2020-01-10 08:00", "2020-01-10 10:00", 10, "Passado"),
            "passado",
        )
        esperar_erro(
            conn, "07. Bloqueio de fim <= início",
            sql_criar, (SALA_ATIVA, USER_B, f"{DATA_TESTE} 12:00", f"{DATA_TESTE} 11:00", 10, "Invertido"),
            "Intervalo de horário inválido",
        )
        esperar_erro(
            conn, "08. Bloqueio de duração < 30 minutos (20 min)",
            sql_criar, (SALA_ATIVA, USER_B, f"{DATA_TESTE} 12:00", f"{DATA_TESTE} 12:20", 10, "Curta"),
            "mínimo 30 minutos",
        )
        esperar_erro(
            conn, "09. Bloqueio de duração > 4 horas (4h01)",
            sql_criar, (SALA_ATIVA, USER_B, f"{DATA_TESTE} 18:00", f"{DATA_TESTE} 22:01", 10, "Longa"),
            "máximo 4 horas",
        )

        esperar_erro(
            conn, "10. Bloqueio de capacidade excedida (46/45)",
            sql_criar, (SALA_ATIVA, USER_B, f"{DATA_TESTE} 11:00", f"{DATA_TESTE} 12:00", 46, "Lotada"),
            "Capacidade excedida",
        )
        esperar_erro(
            conn, "11. Bloqueio de qtd_participantes = 0 (CHECK)",
            sql_criar, (SALA_ATIVA, USER_B, f"{DATA_TESTE} 11:00", f"{DATA_TESTE} 12:00", 0, "Zero"),
            "qtd_participantes",
        )
        esperar_erro(
            conn, "12. Bloqueio de sala inativa (CI-999)",
            sql_criar, (SALA_INATIVA, USER_B, f"{DATA_TESTE} 11:00", f"{DATA_TESTE} 12:00", 10, "Inativa"),
            "inativa",
        )
        esperar_erro(
            conn, "13. Bloqueio de sala inexistente",
            sql_criar, (9999, USER_B, f"{DATA_TESTE} 11:00", f"{DATA_TESTE} 12:00", 10, "Inexistente"),
            "não encontrada",
        )
        esperar_erro(
            conn, "14. Bloqueio de usuário inexistente",
            sql_criar, (SALA_ATIVA, 9999, f"{DATA_TESTE} 11:00", f"{DATA_TESTE} 12:00", 10, "Inexistente"),
            "não encontrado",
        )
        esperar_erro(
            conn, "15. Bloqueio de finalidade vazia/espaços",
            sql_criar, (SALA_ATIVA, USER_B, f"{DATA_TESTE} 11:00", f"{DATA_TESTE} 12:00", 10, "   "),
            "finalidade",
        )
        esperar_erro(
            conn, "16. Bloqueio da 4ª reserva ativa futura (USER_A já tem 3)",
            sql_criar, (2, USER_A, f"{DATA_TESTE} 19:00", f"{DATA_TESTE} 20:00", 10, "4a reserva"),
            "Limite atingido",
        )

        esperar_erro(
            conn, "17. Bloqueio de cancelamento por usuário não titular",
            "SELECT cancelar_reserva(%s, %s);", (r1, USER_B),
            "Acesso negado",
        )
        esperar_erro(
            conn, "18. Bloqueio de cancelamento de reserva inexistente",
            "SELECT cancelar_reserva(%s, %s);", (999999, USER_A),
            "não encontrada",
        )

        with conn.cursor() as cur:
            cur.execute("SELECT cancelar_reserva(%s, %s);", (r1, USER_A))
            cancelado = cur.fetchone()[0]
        conn.commit()
        registrar("19. Cancelamento válido pelo titular", cancelado is True)

        esperar_erro(
            conn, "20. Bloqueio ao cancelar reserva já cancelada",
            "SELECT cancelar_reserva(%s, %s);", (r1, USER_A),
            "já se encontra cancelada",
        )

        r_reuso = criar(conn, SALA_ATIVA, USER_B, "08:00", "10:00", 15, "Reaproveitamento de slot cancelado")
        registrar("21. Reaproveitamento de horário após cancelamento (EXCLUDE parcial)", r_reuso > 0, f"ID #{r_reuso}")

        with conn.cursor() as cur:
            cur.execute(
                "SELECT reserva_id FROM v_agenda_dia WHERE sala_id = %s AND data_reserva = %s::DATE;",
                (SALA_ATIVA, DATA_TESTE),
            )
            ids_agenda = {row[0] for row in cur.fetchall()}
            cur.execute("SELECT taxa_ocupacao(%s, '2026-11-01'::DATE);", (SALA_ATIVA,))
            taxa = cur.fetchone()[0]
            cur.execute("SELECT COUNT(*) FROM mv_ocupacao_mensal;")
            qtd_mv = cur.fetchone()[0]

        views_ok = (r1 not in ids_agenda) and (r_reuso in ids_agenda) and (0 <= taxa <= 100) and (qtd_mv > 0)
        registrar("22. Views (v_agenda_dia, mv_ocupacao_mensal) e taxa_ocupacao()", views_ok)

        with psycopg.connect(**ADMIN_CONFIG) as admin_conn:
            with admin_conn.cursor() as cur:
                cur.execute(
                    "SELECT operacao, status_anterior, status_novo, usuario_banco "
                    "FROM log_reserva WHERE reserva_id = %s ORDER BY log_id;",
                    (r1,),
                )
                logs_r1 = cur.fetchall()

        auditoria_ok = (
            len(logs_r1) == 2
            and logs_r1[0] == ("INSERCAO", None, "ATIVA", "app_reservas")
            and logs_r1[1] == ("CANCELAMENTO", "ATIVA", "CANCELADA", "app_reservas")
        )
        registrar("23. Trigger de auditoria gravou INSERCAO + CANCELAMENTO com SESSION_USER='app_reservas'", auditoria_ok, str(logs_r1) if not auditoria_ok else "")

        esperar_erro(
            conn, "24. Segurança: app_reservas bloqueado em SELECT direto na tabela reserva",
            "SELECT * FROM reserva LIMIT 1;", None,
            "permissão negada", tipo_exc=InsufficientPrivilege,
        )

        ev_s1_inseriu = threading.Event()
        resultado_s2 = {"erro": None}

        def sessao_1():
            with psycopg.connect(**APP_CONFIG) as c1:
                with c1.cursor() as cur:
                    cur.execute(
                        sql_criar,
                        (2, USER_B, f"{DATA_TESTE} 15:00", f"{DATA_TESTE} 17:00", 15, "Concorrencia S1"),
                    )
                    reservas_criadas.append(cur.fetchone()[0])
                ev_s1_inseriu.set()
                time.sleep(0.6)
                c1.commit()

        def sessao_2():
            ev_s1_inseriu.wait(timeout=5)
            with psycopg.connect(**APP_CONFIG) as c2:
                try:
                    with c2.cursor() as cur:
                        cur.execute(
                            sql_criar,
                            (2, 497, f"{DATA_TESTE} 16:00", f"{DATA_TESTE} 18:00", 10, "Concorrencia S2"),
                        )
                    c2.commit()
                except psycopg.Error as e:
                    c2.rollback()
                    resultado_s2["erro"] = e.diag.message_primary if getattr(e, "diag", None) else str(e)

        t1 = threading.Thread(target=sessao_1)
        t2 = threading.Thread(target=sessao_2)
        t1.start()
        t2.start()
        t1.join()
        t2.join()

        conc_ok = resultado_s2["erro"] is not None and "conflito de horário" in resultado_s2["erro"].lower()
        registrar("25. Concorrência: 2 sessões simultâneas no mesmo horário (S1 COMMIT, S2 bloqueada)", conc_ok, resultado_s2["erro"] or "S2 não falhou")

    finally:
        conn.close()
        limpar_testes()

    print("\n==========================================================")
    print(f"RESULTADO FINAL: {passou} PASS | {falhou} FAIL (Total: {passou + falhou})")
    print("==========================================================")


if __name__ == "__main__":
    executar_bateria()