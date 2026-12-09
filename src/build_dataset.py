from pathlib import Path
import duckdb


SQL_PATH = Path("sql/01_build_master_table.sql")
OUTPUT_PATH = Path("data/processed/olist_master.csv")


def main() -> None:
    if not SQL_PATH.exists():
        raise FileNotFoundError(f"No se encontró el archivo SQL en: {SQL_PATH}")

    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    query = SQL_PATH.read_text(encoding="utf-8")

    print("Ejecutando pipeline SQL en DuckDB...")
    con = duckdb.connect()
    df = con.execute(query).df()

    # Validaciones básicas de calidad de datos
    n_rows = len(df)
    n_unique_orders = df["order_id"].nunique()
    assert n_rows == n_unique_orders, (
        f"¡Alerta! Hay pedidos duplicados: {n_rows} filas vs {n_unique_orders} únicos."
    )

    late_rate = df["is_late"].mean() * 100
    min_date = df["purchase_ts"].min()
    max_date = df["purchase_ts"].max()

    # Guardar dataset procesado
    df.to_csv(OUTPUT_PATH, index=False)

    print("\n✅ ¡Tabla maestra creada exitosamente!")
    print(f"   - Archivo guardado en: {OUTPUT_PATH}")
    print(f"   - Total pedidos únicos: {n_rows:,}")
    print(f"   - Total columnas: {df.shape[1]}")
    print(f"   - Rango de fechas: {min_date}  -->  {max_date}")
    print(f"   - Tasa global de retrasos (is_late=1): {late_rate:.2f}%")
    print("\nTop 5 columnas con valores nulos:")
    nulls = (df.isna().mean() * 100).sort_values(ascending=False).head(5)
    for col, pct in nulls.items():
        print(f"   - {col}: {pct:.2f}%")


if __name__ == "__main__":
    main()