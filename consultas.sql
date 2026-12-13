-- Trabalho final GDBD — Manchester City FC
-- Substitua SEU-BUCKET nos locais S3 antes de executar os DDLs/CTAS.
-- Database: datalake_mancity

-- ============================================================
-- 1. Executar o CTAS da Curated
-- ============================================================
CREATE TABLE datalake_city.manchester_city
WITH (
    format = 'PARQUET',
    write_compression = 'SNAPPY',
    external_location = 's3://gdbd-projeto-rfs3199/curated/manchester_city/',
    partitioned_by = ARRAY['year', 'month']
)
AS
WITH jogos_clube AS (
    -- Manchester City como mandante: os gols da casa são os gols do City.
    SELECT
        data,
        visitante AS adversario,
        true AS casa,
        gols_mandante AS gols_pro,
        gols_visitante AS gols_contra
    FROM datalake_city.premier_f646879aa7f520c7d79ad3119243b71b
    WHERE mandante = 'Manchester City FC'

    UNION ALL

    -- Manchester City como visitante: os gols do visitante são os gols do City.
    SELECT
        data,
        mandante AS adversario,
        false AS casa,
        gols_visitante AS gols_pro,
        gols_mandante AS gols_contra
    FROM datalake_city.premier_f646879aa7f520c7d79ad3119243b71b
    WHERE visitante = 'Manchester City FC'
),
com_pontos AS (
    SELECT
        data,
        adversario,
        casa,
        gols_pro,
        gols_contra,
        CASE
            WHEN gols_pro > gols_contra THEN 3
            WHEN gols_pro = gols_contra THEN 1
            ELSE 0
        END AS pontos
    FROM jogos_clube
)
SELECT
    data,
    adversario,
    casa,
    gols_pro,
    gols_contra,
    pontos,
    CAST(year(data) AS VARCHAR) AS year,
    date_format(data, '%m') AS month
FROM com_pontos;

-- ============================================================
-- 2. Validar a camada Curated
-- ============================================================
-- 2.1 linhas
SELECT COUNT(*) AS jogos_do_clube
FROM datalake_city.manchester_city;

-- 2.2 completo
SELECT *
FROM datalake_city.manchester_city
ORDER BY data;

-- 2.3 jogos
SELECT casa, COUNT(*) AS quantidade
FROM datalake_city.manchester_city
GROUP BY casa;

-- 2.4 mês/ano info
SELECT year, month, COUNT(*) AS jogos, SUM(pontos) AS pontos
FROM datalake_city.manchester_city
GROUP BY year, month
ORDER BY year, month;

-- ============================================================
-- 3. Perguntas Finais | .parquet
-- ============================================================

-- 3.1 jogos
SELECT COUNT(*) AS jogos
FROM datalake_city.manchester_city;

-- 3.2 pontos
SELECT SUM(pontos) AS pontos
FROM datalake_city.manchester_city;

-- 3.3 saldo_gols
SELECT SUM(gols_pro) - SUM(gols_contra) AS saldo_gols
FROM datalake_city.manchester_city;

-- 3.4 pontos_casa
SELECT SUM(pontos) AS pontos_casa
FROM datalake_city.manchester_city
WHERE casa = true;

-- 3.5 pontos_fora
SELECT SUM(pontos) AS pontos_fora
FROM datalake_city.manchester_city
WHERE casa = false;

-- 3.6 maior_vitoria_saldo
SELECT COALESCE(
    MAX(CASE WHEN gols_pro > gols_contra THEN gols_pro - gols_contra END),
    0
) AS maior_vitoria_saldo
FROM datalake_city.manchester_city;

-- 3.7 melhor_mes
-- Em caso de empate de pontos, o mês mais antigo vence.
SELECT
    date_format(data, '%Y-%m') AS melhor_mes,
    SUM(pontos) AS pontos_no_mes
FROM datalake_city.manchester_city
GROUP BY 1
ORDER BY pontos_no_mes DESC, melhor_mes ASC
LIMIT 1;

-- 3.8 maior_sequencia_invicta
-- Uma derrota aumenta o identificador do grupo; vitórias e empates contam na sequência.
WITH partidas AS (
    SELECT
        data,
        pontos,
        SUM(CASE WHEN pontos = 0 THEN 1 ELSE 0 END)
            OVER (
                ORDER BY data
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ) AS grupo
    FROM datalake_city.manchester_city
),
sequencias AS (
    SELECT
        grupo,
        SUM(CASE WHEN pontos > 0 THEN 1 ELSE 0 END) AS tamanho
    FROM partidas
    GROUP BY grupo
)
SELECT COALESCE(MAX(tamanho), 0) AS maior_sequencia_invicta
FROM sequencias;

-- ============================================================
-- 4. Perguntas Finais | .csv
-- ============================================================

-- 4.1 jogos
SELECT COUNT(*) AS jogos
FROM datalake_city.premier_clean_city;

-- 4.2 pontos
SELECT SUM(pontos) AS pontos
FROM datalake_city.premier_clean_city;

-- 4.3 saldo_gols
SELECT SUM(gols_pro) - SUM(gols_contra) AS saldo_gols
FROM datalake_city.premier_clean_city;

-- 4.4 pontos_casa
SELECT SUM(pontos) AS pontos_casa
FROM datalake_city.premier_clean_city
WHERE casa = TRUE;

-- 4.5 pontos_fora
SELECT SUM(pontos) AS pontos_fora
FROM datalake_city.premier_clean_city
WHERE casa = FALSE;

-- 4.6 maior_vitoria_saldo
SELECT COALESCE(
    MAX(CASE WHEN gols_pro > gols_contra THEN gols_pro - gols_contra END),
    0
) AS maior_vitoria_saldo
FROM datalake_city.premier_clean_city;

-- 4.7 melhor_mes
SELECT
    DATE_FORMAT(data, '%Y-%m') AS melhor_mes,
    SUM(pontos) AS pontos_no_mes
FROM datalake_city.premier_clean_city
GROUP BY 1
ORDER BY pontos_no_mes DESC, melhor_mes ASC
LIMIT 1;

-- 4.8 maior_sequencia_invicta
WITH partidas AS (
    SELECT
        data,
        pontos,
        SUM(CASE WHEN pontos = 0 THEN 1 ELSE 0 END) OVER (
            ORDER BY data
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS grupo
    FROM datalake_city.premier_clean_city
), sequencias AS (
    SELECT
        grupo,
        SUM(CASE WHEN pontos > 0 THEN 1 ELSE 0 END) AS tamanho
    FROM partidas
    GROUP BY grupo
)
SELECT COALESCE(MAX(tamanho), 0) AS maior_sequencia_invicta
FROM sequencias;
