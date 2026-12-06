import psycopg

DB_CONFIG = {
    "host": "localhost",
    "port": 5432,
    "dbname": "sistema_reservas",
    "user": "app_reservas",
    "password": "app_reservas_123",
}


def extrair_erro_pg(err: psycopg.Error) -> str:
    if getattr(err, "diag", None) and err.diag.message_primary:
        return err.diag.message_primary
    return str(err).strip()


def listar_agenda_sala(conn: psycopg.Connection) -> None:
    entrada = input("ID ou código da sala (ex: 1 ou CI-101): ").strip().upper()
    data_str = input("Data (AAAA-MM-DD, ex: 2026-12-08): ").strip()

    if entrada.isdigit():
        filtro_sql = "sala_id = %s::INTEGER"
    else:
        filtro_sql = "codigo_sala = %s"

    query = f"""
        SELECT reserva_id, codigo_sala, nome_sala,
               to_char(inicio, 'HH24:MI') AS hora_inicio,
               to_char(fim, 'HH24:MI') AS hora_fim,
               responsavel, qtd_participantes, capacidade_sala, finalidade
        FROM v_agenda_dia
        WHERE {filtro_sql}
          AND data_reserva = %s::DATE
        ORDER BY inicio;
    """
    try:
        with conn.cursor() as cur:
            cur.execute(query, (entrada, data_str))
            rows = cur.fetchall()

        if not rows:
            print(f"\nNenhuma reserva ativa encontrada para '{entrada}' em {data_str}.")
            return

        print(f"\n=== Agenda de {rows[0][1]} ({rows[0][2]}) em {data_str} ===")
        print(f"{'ID':<6} {'Horário':<13} {'Lotação':<10} {'Responsável':<22} {'Finalidade'}")
        print("-" * 80)
        for r in rows:
            horario = f"{r[3]} - {r[4]}"
            lotacao = f"{r[6]}/{r[7]}"
            print(f"{r[0]:<6} {horario:<13} {lotacao:<10} {r[5]:<22} {r[8]}")
    except psycopg.Error as e:
        conn.rollback()
        print(f"\n[ERRO DO BANCO]: {extrair_erro_pg(e)}")


def criar_reserva(conn: psycopg.Connection) -> None:
    try:
        print("Salas: 1-4 (CI-101..104) | 5-6 (CI-201..202) | 7-12 (LAB-01..06) | 13-14 (AUD-01..02) | 15 (CI-301)")
        sala_id = int(input("ID da sala (1 a 15): "))
        usuario_id = int(input("ID do usuário (1 a 500): ").strip())
        inicio = input("Início (AAAA-MM-DD HH:MM, ex: 2026-12-08 08:00): ").strip()
        fim = input("Fim    (AAAA-MM-DD HH:MM, ex: 2026-12-08 10:00): ").strip()
        qtd = int(input("Quantidade de participantes: ").strip())
        finalidade = input("Finalidade da reserva: ").strip()
    except ValueError:
        print("\n[ERRO DE ENTRADA]: IDs e quantidade devem ser números inteiros.")
        return

    query = """
        SELECT criar_reserva(
            %s::INTEGER,
            %s::INTEGER,
            %s::TIMESTAMPTZ,
            %s::TIMESTAMPTZ,
            %s::INTEGER,
            %s::VARCHAR
        );
    """
    try:
        with conn.cursor() as cur:
            cur.execute(query, (sala_id, usuario_id, inicio, fim, qtd, finalidade))
            novo_id = cur.fetchone()[0]
        conn.commit()
        print(f"\n[SUCESSO]: Reserva criada com ID #{novo_id}!")
    except psycopg.Error as e:
        conn.rollback()
        print(f"\n[ERRO DO BANCO]: {extrair_erro_pg(e)}")


def cancelar_reserva(conn: psycopg.Connection) -> None:
    try:
        reserva_id = int(input("ID da reserva a cancelar: ").strip())
        usuario_id = int(input("ID do usuário titular da reserva: ").strip())
    except ValueError:
        print("\n[ERRO DE ENTRADA]: IDs devem ser números inteiros.")
        return

    try:
        with conn.cursor() as cur:
            cur.execute("SELECT cancelar_reserva(%s::INTEGER, %s::INTEGER);", (reserva_id, usuario_id))
            ok = cur.fetchone()[0]
        conn.commit()
        if ok:
            print(f"\n[SUCESSO]: Reserva #{reserva_id} cancelada e registrada no log de auditoria.")
    except psycopg.Error as e:
        conn.rollback()
        print(f"\n[ERRO DO BANCO]: {extrair_erro_pg(e)}")


def relatorio_ocupacao_mensal(conn: psycopg.Connection) -> None:
    ano_mes = input("Mês de referência (AAAA-MM, ex: 2026-11): ").strip()

    query = """
        SELECT codigo_sala, nome_sala, bloco,
               total_reservas_ativas, total_cancelamentos,
               horas_reservadas, taxa_ocupacao_pct
        FROM mv_ocupacao_mensal
        WHERE ano_mes = %s
        ORDER BY taxa_ocupacao_pct DESC, codigo_sala ASC;
    """
    try:
        with conn.cursor() as cur:
            cur.execute(query, (ano_mes,))
            rows = cur.fetchall()

        if not rows:
            print(f"\nNenhum dado consolidado encontrado para o mês {ano_mes}.")
            return

        print(f"\n=== Relatório de Ocupação Mensal ({ano_mes}) ===")
        print(f"{'Sala':<8} {'Nome':<32} {'Ativas':<7} {'Canc.':<7} {'Horas':<8} {'Ocupação'}")
        print("-" * 80)
        for r in rows:
            print(f"{r[0]:<8} {r[1]:<32} {r[3]:<7} {r[4]:<7} {r[5]:<8} {r[6]}%")
    except psycopg.Error as e:
        conn.rollback()
        print(f"\n[ERRO DO BANCO]: {extrair_erro_pg(e)}")


def menu() -> None:
    try:
        conn = psycopg.connect(**DB_CONFIG)
    except psycopg.Error as e:
        print(f"Falha ao conectar ao PostgreSQL: {extrair_erro_pg(e)}")
        return

    with conn:
        while True:
            print("\n==============================================")
            print("  SISTEMA DE RESERVA DE SALAS E LABORATÓRIOS")
            print("==============================================")
            print("1. Listar agenda de uma sala em um dia")
            print("2. Criar reserva")
            print("3. Cancelar reserva")
            print("4. Exibir relatório de ocupação mensal")
            print("0. Sair")
            opcao = input("Escolha uma opção: ").strip()

            if opcao == "1":
                listar_agenda_sala(conn)
            elif opcao == "2":
                criar_reserva(conn)
            elif opcao == "3":
                cancelar_reserva(conn)
            elif opcao == "4":
                relatorio_ocupacao_mensal(conn)
            elif opcao == "0":
                print("Encerrando...")
                break
            else:
                print("Opção inválida.")


if __name__ == "__main__":
    menu()