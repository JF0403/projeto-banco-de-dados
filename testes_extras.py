import os
import time
import threading
from decimal import Decimal
import psycopg
from psycopg.errors import CheckViolation, ForeignKeyViolation, RestrictViolation

APP_CONFIG = {
    "host": "localhost",
    "port": 5432,
    "dbname": "sistema_reservas",
    "user": "app_reservas",
    "password": "app_reservas_123",
}

PG_PASSWORD = os.getenv("PGPASSWORD") or input("Senha do superusuário postgres: ")
ADMIN_CONFIG = {
    "host": "localhost",
    "port": 5432,
    "dbname": "sistema_reservas",
    "user": "postgres",
    "password": PG_PASSWORD,
}

passou = 0
falhou = 0
reservas_criadas = []
lock_lista = threading.Lock()


def registrar(nome: str, ok: bool, detalhe: str = ""):
    global passou, falhou
    status = "PASS" if ok else "FAIL"
    if ok:
        passou += 1
    else:
        falhou += 1
    sufixo = f" -> {detalhe}" if detalhe else ""
    print(f"[{status}] {nome}{sufixo}")


def add_reserva(rid: int):
    with lock_lista:
        reservas_criadas.append(rid)


def limpar():
    with psycopg.connect(**ADMIN_CONFIG) as admin_conn:
        with admin_conn.cursor() as cur:
            cur.execute("UPDATE usuario SET ativo = TRUE WHERE usuario_id = 496;")
            if reservas_criadas:
                cur.execute("DELETE FROM log_reserva WHERE reserva_id = ANY(%s);", (reservas_criadas,))
                cur.execute("DELETE FROM reserva WHERE reserva_id = ANY(%s);", (reservas_criadas,))
        admin_conn.commit()


def executar_extras():
    print("\n=== BATERIA COMPLEMENTAR DE TESTES (26 a 32) ===\n")
    sql_criar = "SELECT criar_reserva(%s, %s, %s::TIMESTAMPTZ, %s::TIMESTAMPTZ, %s, %s);"

    try:
        with psycopg.connect(**APP_CONFIG) as app_conn:
            with app_conn.cursor() as cur:
                cur.execute(sql_criar, (1, 496, "2027-05-11 08:00", "2027-05-11 10:00", 15, "Teste Update"))
                r_alt = cur.fetchone()[0]
                add_reserva(r_alt)
            app_conn.commit()

        time.sleep(0.05)
        with psycopg.connect(**ADMIN_CONFIG) as admin_conn:
            with admin_conn.cursor() as cur:
                cur.execute("UPDATE reserva SET qtd_participantes = 25 WHERE reserva_id = %s;", (r_alt,))
                admin_conn.commit()
                cur.execute("SELECT atualizado_em > criado_em FROM reserva WHERE reserva_id = %s;", (r_alt,))
                ts_ok = cur.fetchone()[0]
                cur.execute(
                    "SELECT operacao FROM log_reserva WHERE reserva_id = %s ORDER BY log_id;",
                    (r_alt,),
                )
                ops = [row[0] for row in cur.fetchall()]
        registrar("26. Auditoria de ALTERACAO (UPDATE) e atualizado_em", ts_ok and ops == ["INSERCAO", "ALTERACAO"], str(ops))

        with psycopg.connect(**ADMIN_CONFIG) as admin_conn:
            with admin_conn.cursor() as cur:
                cur.execute("UPDATE usuario SET ativo = FALSE WHERE usuario_id = 496;")
            admin_conn.commit()

        with psycopg.connect(**APP_CONFIG) as app_conn:
            try:
                with app_conn.cursor() as cur:
                    cur.execute(sql_criar, (2, 496, "2027-05-11 10:00", "2027-05-11 12:00", 10, "User inativo"))
                app_conn.commit()
                registrar("27. Bloqueio de usuário inativo", False, "Inserção foi aceita")
            except psycopg.Error as e:
                app_conn.rollback()
                msg = e.diag.message_primary or str(e)
                registrar("27. Bloqueio de usuário inativo", "inativo" in msg.lower(), msg)

        dom_email_ok = dom_tipo_ok = False
        with psycopg.connect(**ADMIN_CONFIG) as admin_conn:
            try:
                with admin_conn.cursor() as cur:
                    cur.execute("INSERT INTO usuario (nome, email, matricula, tipo_usuario) VALUES ('X', 'email_invalido', 'MAT9991', 'ALUNO');")
                admin_conn.commit()
            except CheckViolation:
                admin_conn.rollback()
                dom_email_ok = True

            try:
                with admin_conn.cursor() as cur:
                    cur.execute("INSERT INTO usuario (nome, email, matricula, tipo_usuario) VALUES ('X', 'valido@ufpb.br', 'MAT9992', 'VISITANTE');")
                admin_conn.commit()
            except CheckViolation:
                admin_conn.rollback()
                dom_tipo_ok = True

        registrar("28. Validação de DOMAINs (email_dom e tipo_usuario_dom)", dom_email_ok and dom_tipo_ok)

        restrict_ok = True
        with psycopg.connect(**ADMIN_CONFIG) as admin_conn:
            for cmd in [
                ("DELETE FROM sala WHERE sala_id = %s;", (1,)),
                ("DELETE FROM usuario WHERE usuario_id = %s;", (496,)),
                ("DELETE FROM reserva WHERE reserva_id = %s;", (r_alt,)),
            ]:
                try:
                    with admin_conn.cursor() as cur:
                        cur.execute(cmd[0], cmd[1])
                    admin_conn.commit()
                    restrict_ok = False
                except (ForeignKeyViolation, RestrictViolation):
                    admin_conn.rollback()
        registrar("29. Integridade ON DELETE RESTRICT (sala, usuario e log_reserva)", restrict_ok)

        ev_s1 = threading.Event()
        res_s2 = {"id": None, "erro": None}

        def s1_rollback():
            with psycopg.connect(**APP_CONFIG) as c1:
                with c1.cursor() as cur:
                    cur.execute(sql_criar, (4, 495, "2027-05-12 10:00", "2027-05-12 12:00", 10, "S1 vai dar rollback"))
                ev_s1.set()
                time.sleep(0.5)
                c1.rollback()

        def s2_sucesso():
            ev_s1.wait(timeout=5)
            with psycopg.connect(**APP_CONFIG) as c2:
                try:
                    with c2.cursor() as cur:
                        cur.execute(sql_criar, (4, 494, "2027-05-12 11:00", "2027-05-12 13:00", 10, "S2 deve passar"))
                        rid = cur.fetchone()[0]
                        add_reserva(rid)
                        res_s2["id"] = rid
                    c2.commit()
                except psycopg.Error as e:
                    c2.rollback()
                    res_s2["erro"] = str(e)

        t1 = threading.Thread(target=s1_rollback)
        t2 = threading.Thread(target=s2_sucesso)
        t1.start(); t2.start(); t1.join(); t2.join()
        registrar("30. Concorrência: S1 dá ROLLBACK e S2 conclui reserva", res_s2["id"] is not None, f"ID #{res_s2['id']}" if res_s2["id"] else res_s2["erro"])

        user_race = 493
        with psycopg.connect(**APP_CONFIG) as app_conn:
            with app_conn.cursor() as cur:
                for sala_i in (1, 2):
                    cur.execute(sql_criar, (sala_i, user_race, "2027-05-13 08:00", "2027-05-13 10:00", 10, f"Base {sala_i}"))
                    add_reserva(cur.fetchone()[0])
            app_conn.commit()

        barreira = threading.Barrier(2)
        sucessos = []
        erros_limite = []

        def tentar_reserva_concorrente(sala_id):
            with psycopg.connect(**APP_CONFIG) as c:
                barreira.wait()
                try:
                    with c.cursor() as cur:
                        cur.execute(sql_criar, (sala_id, user_race, "2027-05-13 14:00", "2027-05-13 16:00", 10, "Disputa limite"))
                        rid = cur.fetchone()[0]
                        add_reserva(rid)
                    c.commit()
                    with lock_lista:
                        sucessos.append(rid)
                except psycopg.Error as e:
                    c.rollback()
                    msg = e.diag.message_primary or str(e)
                    if "limite atingido" in msg.lower():
                        with lock_lista:
                            erros_limite.append(msg)

        ta = threading.Thread(target=tentar_reserva_concorrente, args=(3,))
        tb = threading.Thread(target=tentar_reserva_concorrente, args=(4,))
        ta.start(); tb.start(); ta.join(); tb.join()
        registrar("31. Race condition no limite de 3 reservas (FOR UPDATE)", len(sucessos) == 1 and len(erros_limite) == 1, f"sucessos={len(sucessos)}, bloqueios={len(erros_limite)}")

        with psycopg.connect(**APP_CONFIG) as app_conn:
            sala_inex_ok = False
            try:
                with app_conn.cursor() as cur:
                    cur.execute("SELECT taxa_ocupacao(9999, '2027-05-01'::DATE);")
            except psycopg.Error as e:
                app_conn.rollback()
                sala_inex_ok = "não encontrada" in (e.diag.message_primary or "").lower()

            with app_conn.cursor() as cur:
                cur.execute(sql_criar, (5, 492, "2027-05-31 23:00", "2027-06-01 01:00", 10, "Virada de mes"))
                add_reserva(cur.fetchone()[0])
            app_conn.commit()

            with app_conn.cursor() as cur:
                cur.execute("SELECT taxa_ocupacao(5, '2027-05-01'::DATE), taxa_ocupacao(5, '2027-06-01'::DATE);")
                t_maio, t_junho = cur.fetchone()

        # Maio: 1h / (31 * 14h) = 0.23% | Junho: 1h / (30 * 14h) = 0.24%
        taxa_ok = sala_inex_ok and t_maio == Decimal("0.23") and t_junho == Decimal("0.24")
        registrar("32. taxa_ocupacao(): sala inexistente e corte na virada de mês", taxa_ok, f"maio={t_maio}%, junho={t_junho}%")

    finally:
        limpar()

    print("\n==========================================================")
    print(f"RESULTADO COMPLEMENTAR: {passou} PASS | {falhou} FAIL (Total: {passou + falhou})")
    print("==========================================================")


if __name__ == "__main__":
    executar_extras()