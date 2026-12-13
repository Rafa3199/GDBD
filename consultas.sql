-- Trabalho final GDBD — Manchester City FC
-- Substitua SEU-BUCKET nos locais S3 antes de executar os DDLs/CTAS.
-- Database: datalake_mancity

-- ============================================================
-- 1. DATABASE E TABELA RAW
-- ============================================================

CREATE DATABASE IF NOT EXISTS datalake_mancity;

CREATE EXTERNAL TABLE datalake_mancity.raw_premier (
    raw_date string,
    hometeam string,
    awayteam string,
    fthg string,
    ftag string
)
ROW FORMAT SERDE 'org.apache.hadoop.hive.serde2.OpenCSVSerde'
WITH SERDEPROPERTIES (
    'separatorChar' = ',',
    'quoteChar' = '"',
    'escapeChar' = '\\'
)
STORED AS TEXTFILE
LOCATION 's3://SEU-BUCKET/raw/premier/'
TBLPROPERTIES ('skip.header.line.count' = '1');

-- Conferência da Raw
SELECT COUNT(*) AS total_linhas_raw
FROM datalake_mancity.raw_premier;

-- ============================================================
-- 2. RAW -> CLEAN
-- ============================================================

CREATE TABLE datalake_mancity.clean_matches
WITH (
    format = 'PARQUET',
    parquet_compression = 'SNAPPY',
    external_location = 's3://SEU-BUCKET/clean/matches/'
)
AS
WITH parsed AS (
    SELECT
        CAST(TRY(date_parse(trim(raw_date), '%Y-%m-%d')) AS DATE) AS match_date,
        trim(regexp_replace(hometeam, ' +', ' ')) AS hometeam,
        trim(regexp_replace(awayteam, ' +', ' ')) AS awayteam,
        TRY_CAST(trim(fthg) AS INTEGER) AS fthg,
        TRY_CAST(trim(ftag) AS INTEGER) AS ftag
    FROM datalake_mancity.raw_premier
)
SELECT
    match_date,
    hometeam,
    awayteam,
    fthg,
    ftag
FROM parsed
WHERE match_date IS NOT NULL
  AND fthg IS NOT NULL
  AND ftag IS NOT NULL;

-- Conferências da Clean
SELECT COUNT(*) AS total_linhas_clean
FROM datalake_mancity.clean_matches;

SELECT DISTINCT hometeam
FROM datalake_mancity.clean_matches
WHERE hometeam LIKE '%Manchester City%';

-- ============================================================
-- 3. CLEAN -> CURATED: UMA LINHA POR JOGO DO MANCHESTER CITY
-- ============================================================

CREATE TABLE datalake_mancity.man_city_matches
WITH (
    format = 'PARQUET',
    parquet_compression = 'SNAPPY',
    partitioned_by = ARRAY['year', 'month'],
    external_location = 's3://SEU-BUCKET/curated/man_city_matches/'
)
AS
WITH club_games AS (
    SELECT
        match_date AS data,
        awayteam AS adversario,
        true AS casa,
        fthg AS gols_pro,
        ftag AS gols_contra
    FROM datalake_mancity.clean_matches
    WHERE hometeam = 'Manchester City FC'

    UNION ALL

    SELECT
        match_date AS data,
        hometeam AS adversario,
        false AS casa,
        ftag AS gols_pro,
        fthg AS gols_contra
    FROM datalake_mancity.clean_matches
    WHERE awayteam = 'Manchester City FC'
),
scored AS (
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
    FROM club_games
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
FROM scored;

-- Conferências da Curated
SELECT COUNT(*) AS jogos_do_clube
FROM datalake_mancity.man_city_matches;

SELECT *
FROM datalake_mancity.man_city_matches
ORDER BY data;

SELECT casa, COUNT(*) AS quantidade
FROM datalake_mancity.man_city_matches
GROUP BY casa;

-- ============================================================
-- 4. OITO RESPOSTAS PARA entrega.json
-- ============================================================

-- 4.1 jogos
SELECT COUNT(*) AS jogos
FROM datalake_mancity.man_city_matches;

-- 4.2 pontos
SELECT SUM(pontos) AS pontos
FROM datalake_mancity.man_city_matches;

-- 4.3 saldo_gols
SELECT SUM(gols_pro) - SUM(gols_contra) AS saldo_gols
FROM datalake_mancity.man_city_matches;

-- 4.4 pontos_casa
SELECT SUM(pontos) AS pontos_casa
FROM datalake_mancity.man_city_matches
WHERE casa = true;

-- 4.5 pontos_fora
SELECT SUM(pontos) AS pontos_fora
FROM datalake_mancity.man_city_matches
WHERE casa = false;

-- 4.6 maior_vitoria_saldo
SELECT COALESCE(
    MAX(CASE WHEN gols_pro > gols_contra THEN gols_pro - gols_contra END),
    0
) AS maior_vitoria_saldo
FROM datalake_mancity.man_city_matches;

-- 4.7 melhor_mes
-- Em caso de empate de pontos, o mês mais antigo vence.
SELECT
    date_format(data, '%Y-%m') AS melhor_mes,
    SUM(pontos) AS pontos_no_mes
FROM datalake_mancity.man_city_matches
GROUP BY 1
ORDER BY pontos_no_mes DESC, melhor_mes ASC
LIMIT 1;

-- 4.8 maior_sequencia_invicta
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
    FROM datalake_mancity.man_city_matches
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
-- 5. MEDIÇÃO: PONTOS DO MANCHESTER CITY EM DEZEMBRO DE 2024
-- ============================================================

-- 5.1 Consulta na Raw (CSV): calcula pontos e identifica casa/fora.
WITH matches AS (
    SELECT
        trim(regexp_replace(hometeam, ' +', ' ')) AS home_team,
        trim(regexp_replace(awayteam, ' +', ' ')) AS away_team,
        TRY_CAST(trim(fthg) AS INTEGER) AS home_goals,
        TRY_CAST(trim(ftag) AS INTEGER) AS away_goals
    FROM datalake_mancity.raw_premier
    WHERE substr(trim(raw_date), 1, 7) = '2024-12'
),
city_matches AS (
    SELECT *
    FROM matches
    WHERE home_team = 'Manchester City FC'
       OR away_team = 'Manchester City FC'
)
SELECT
    SUM(
        CASE
            WHEN home_team = 'Manchester City FC' THEN
                CASE
                    WHEN home_goals > away_goals THEN 3
                    WHEN home_goals = away_goals THEN 1
                    ELSE 0
                END
            ELSE
                CASE
                    WHEN away_goals > home_goals THEN 3
                    WHEN away_goals = home_goals THEN 1
                    ELSE 0
                END
        END
    ) AS pontos_dezembro_2024
FROM city_matches
WHERE home_goals IS NOT NULL
  AND away_goals IS NOT NULL;

-- 5.2 Consulta equivalente na Curated (Parquet particionado).
SELECT SUM(pontos) AS pontos_dezembro_2024
FROM datalake_mancity.man_city_matches
WHERE year = '2024'
  AND month = '12';

-- ============================================================
-- 6. CONSULTA FINAL DE INSPEÇÃO
-- ============================================================

SELECT *
FROM datalake_mancity.man_city_matches
ORDER BY data;
