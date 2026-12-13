-- Trabalho final GDBD — Manchester City FC
-- Substitua SEU-BUCKET nos locais S3 antes de executar os DDLs/CTAS.
-- Database: datalake_mancity

-- ============================================================
-- 1. OITO RESPOSTAS PARA entrega.json
-- ============================================================

-- 1.1 jogos
SELECT COUNT(*) AS jogos
FROM datalake_mancity.man_city_matches;

-- 1.2 pontos
SELECT SUM(pontos) AS pontos
FROM datalake_mancity.man_city_matches;

-- 1.3 saldo_gols
SELECT SUM(gols_pro) - SUM(gols_contra) AS saldo_gols
FROM datalake_mancity.man_city_matches;

-- 1.4 pontos_casa
SELECT SUM(pontos) AS pontos_casa
FROM datalake_mancity.man_city_matches
WHERE casa = true;

-- 1.5 pontos_fora
SELECT SUM(pontos) AS pontos_fora
FROM datalake_mancity.man_city_matches
WHERE casa = false;

-- 1.6 maior_vitoria_saldo
SELECT COALESCE(
    MAX(CASE WHEN gols_pro > gols_contra THEN gols_pro - gols_contra END),
    0
) AS maior_vitoria_saldo
FROM datalake_mancity.man_city_matches;

-- 1.7 melhor_mes
-- Em caso de empate de pontos, o mês mais antigo vence.
SELECT
    date_format(data, '%Y-%m') AS melhor_mes,
    SUM(pontos) AS pontos_no_mes
FROM datalake_mancity.man_city_matches
GROUP BY 1
ORDER BY pontos_no_mes DESC, melhor_mes ASC
LIMIT 1;

-- 1.8 maior_sequencia_invicta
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
