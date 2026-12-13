# Trabalho final GDBD — Passo a passo: Manchester City FC

> **Objetivo:** montar o Data Lake da temporada 2024/25 com as três camadas `Raw → Clean → Curated`, responder às oito perguntas sobre o Manchester City FC e medir a diferença de leitura entre CSV e Parquet particionado.
>
> **Caminho adotado neste roteiro:** usar o Athena com `DDL` e `CTAS` para criar as tabelas e transformar os dados. Essa rota é aceita pelo enunciado e evita depender de Glue Job/Crawler. O Athena registra as tabelas criadas no Glue Data Catalog.

**Região AWS:** N. Virginia (`us-east-1`). Faça os passos na mesma conta AWS e região.

## 0. Preparar o ambiente

Você precisa do CSV original com os 380 jogos da Premier League 2024/25. Coloque o arquivo na pasta de trabalho e dê a ele o nome `premier.csv`.

O arquivo deve ser um CSV de verdade, com vírgulas como separador e este cabeçalho:

```csv
Date,HomeTeam,AwayTeam,FTHG,FTAG
```

Não copie a tabela Markdown com os caracteres `|`; use o arquivo `.csv` original. Os campos de gols representam os gols do mandante (`FTHG`) e do visitante (`FTAG`).

Abra o [AWS CloudShell](https://us-east-1.console.aws.amazon.com/cloudshell/home?region=us-east-1) ou um terminal com AWS CLI configurada. No CloudShell, use **Actions > Upload file** para enviar `premier.csv`.

Defina as variáveis:

```bash
export REGION="us-east-1"
export ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
export BUCKET="gdbd-mancity-${ACCOUNT_ID}-$RANDOM"
export DB="datalake_mancity"

echo "Bucket: $BUCKET"
echo "Database: $DB"
```

Anote o nome do bucket. Ele será usado nos próximos passos.

## 1. Criar o bucket e carregar a camada Raw

**Porquê:** a camada **Raw** guarda o arquivo original, sem alterar nomes de times, datas ou placares. Ela permite refazer as transformações a partir da fonte.

Crie o bucket e envie o CSV para a pasta `raw/premier/`:

```bash
aws s3 mb "s3://$BUCKET" --region "$REGION"
aws s3 cp premier.csv "s3://$BUCKET/raw/premier/premier.csv"
```

**Como saber que deu certo:** abra o [Amazon S3](https://console.aws.amazon.com/s3/), entre no bucket criado e confira se existe `raw/premier/premier.csv`.

## 2. Criar o database e catalogar o CSV Raw

**Porquê:** o database organiza as tabelas do Data Lake. A tabela Raw informa ao Athena como interpretar as cinco colunas do CSV.

1. Abra o [Amazon Athena](https://console.aws.amazon.com/athena/) na região `us-east-1`.
2. Entre no **Query editor**.
3. Em **Settings > Manage**, configure **Query result location** como `s3://SEU-BUCKET/athena-results/`, substituindo `SEU-BUCKET` pelo nome criado no passo 0. Salve.
4. Execute o SQL abaixo, também disponível em `consultas-manchester-city.sql`.

```sql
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
```

**Como saber que deu certo:** no Athena, o database `datalake_mancity` aparece na lista. A tabela `raw_premier` deve aparecer dentro dele.

Valide a leitura:

```sql
SELECT *
FROM datalake_mancity.raw_premier
LIMIT 10;

SELECT COUNT(*) AS total_linhas_raw
FROM datalake_mancity.raw_premier;
```

O total esperado é **380 jogos**. Se aparecer uma linha com os nomes das colunas ou os campos ficarem deslocados, confira o cabeçalho e o delimitador do arquivo.

> **Importante:** substitua `SEU-BUCKET` pelo bucket real em todos os comandos SQL deste roteiro. O Athena não interpreta automaticamente a variável `$BUCKET` do terminal.

## 3. Transformar Raw → Clean com CTAS

**Porquê:** a camada **Clean** corrige os tipos, padroniza os nomes dos times e remove registros sem data ou placar válido. A data passa a ser `DATE` e os gols passam a ser `INTEGER`. O resultado será armazenado em Parquet com compressão Snappy.

A limpeza também consolida espaços repetidos nos nomes. Isso é relevante porque os nomes dos clubes no CSV podem aparecer com espaços excedentes; por exemplo, `Manchester   City FC` deve virar `Manchester City FC`.

No Athena, execute:

```sql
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
```

**Como saber que deu certo:** a tabela `clean_matches` aparece no database `datalake_mancity` e o S3 contém arquivos `.parquet` em `clean/matches/`.

Valide os tipos, a quantidade e o nome do clube:

```sql
SELECT *
FROM datalake_mancity.clean_matches
LIMIT 10;

SELECT COUNT(*) AS total_linhas_clean
FROM datalake_mancity.clean_matches;

SELECT DISTINCT hometeam
FROM datalake_mancity.clean_matches
WHERE hometeam LIKE '%Manchester City%';
```

O esperado é que todos os registros válidos sejam mantidos — neste conjunto, 380 linhas — e que o nome apareça padronizado como `Manchester City FC`.

> **Atenção ao CTAS:** o caminho informado em `external_location` precisa estar vazio antes da criação. Se for repetir o passo, apague primeiro os arquivos do prefixo `clean/matches/` e remova a tabela anterior do catálogo.

## 4. Criar a camada Curated: uma linha por jogo do Manchester City

**Porquê:** a camada **Curated** não é apenas uma cópia limpa dos jogos. Ela muda a perspectiva: cada linha representa um jogo do Manchester City, independentemente de ele ter sido mandante ou visitante.

A tabela terá as colunas:

| Coluna | Significado |
|---|---|
| `data` | Data do jogo |
| `adversario` | Clube adversário |
| `casa` | `true` se o Manchester City foi mandante; `false` se foi visitante |
| `gols_pro` | Gols marcados pelo Manchester City |
| `gols_contra` | Gols sofridos pelo Manchester City |
| `pontos` | 3 por vitória, 1 por empate e 0 por derrota |
| `year` | Ano da partida, usado como partição |
| `month` | Mês da partida, usado como partição |

Execute o CTAS:

```sql
CREATE TABLE datalake_mancity.man_city_matches
WITH (
    format = 'PARQUET',
    parquet_compression = 'SNAPPY',
    partitioned_by = ARRAY['year', 'month'],
    external_location = 's3://SEU-BUCKET/curated/man_city_matches/'
)
AS
WITH club_games AS (
    -- Quando o Manchester City é mandante
    SELECT
        match_date AS data,
        awayteam AS adversario,
        true AS casa,
        fthg AS gols_pro,
        ftag AS gols_contra
    FROM datalake_mancity.clean_matches
    WHERE hometeam = 'Manchester City FC'

    UNION ALL

    -- Quando o Manchester City é visitante: inverte gols a favor e contra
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
```

**Por que as colunas de partição ficam no final?** No CTAS do Athena, as colunas usadas em `partitioned_by` devem ser as últimas colunas do `SELECT`. Por isso `year` e `month` aparecem no final.

**Como saber que deu certo:** a tabela `man_city_matches` aparece no database e o S3 contém pastas semelhantes a `year=2024/month=08/` dentro de `curated/man_city_matches/`.

Faça estas validações:

```sql
SELECT COUNT(*) AS jogos_do_clube
FROM datalake_mancity.man_city_matches;

SELECT *
FROM datalake_mancity.man_city_matches
ORDER BY data;

SELECT casa, COUNT(*) AS quantidade
FROM datalake_mancity.man_city_matches
GROUP BY casa;

SELECT year, month, COUNT(*) AS jogos, SUM(pontos) AS pontos
FROM datalake_mancity.man_city_matches
GROUP BY year, month
ORDER BY year, month;
```

O Manchester City deve ter **38 linhas**, uma por jogo na temporada. Confira também partidas em casa e fora. A soma das quantidades por `casa` precisa ser 38.

## 5. Responder às oito perguntas com Athena

**Porquê:** agora as consultas usam a visão do clube. Não é necessário inverter mandante/visitante novamente: `gols_pro`, `gols_contra`, `pontos` e `casa` já estão na perspectiva do Manchester City.

Execute as oito consultas do arquivo `consultas-manchester-city.sql`. Elas correspondem às chaves que devem ser preenchidas no campo `respostas` do `entrega.json`.

| Chave do `entrega.json` | O que copiar do resultado |
|---|---|
| `jogos` | Quantidade de linhas/jogos |
| `pontos` | Soma de `pontos` |
| `saldo_gols` | Soma de gols pró menos gols contra |
| `pontos_casa` | Pontos somados nos jogos com `casa = true` |
| `pontos_fora` | Pontos somados nos jogos com `casa = false` |
| `maior_vitoria_saldo` | Maior diferença de gols em uma vitória |
| `melhor_mes` | Mês com mais pontos, no formato `AAAA-MM` |
| `maior_sequencia_invicta` | Maior sequência de vitórias/empates consecutivos |

**Critério do melhor mês:** a consulta ordena primeiro pelos pontos em ordem decrescente e, em caso de empate, pelo mês em ordem crescente. Assim, retorna o mês mais antigo entre os empatados.

**Critério de sequência invicta:** vitória e empate contam como jogos sem derrota; uma derrota encerra a sequência. A consulta usa uma função de janela para identificar os blocos entre derrotas.

Anote os resultados exatamente como retornados pelo Athena. O arquivo `entrega.json` deve seguir a estrutura do modelo oficial do trabalho; não crie outro formato por conta própria.

### Resultado esperado para conferência

Calculando os jogos do Manchester City que aparecem no CSV enviado, os resultados esperados são:

| Chave | Valor esperado |
|---|---:|
| `jogos` | 38 |
| `pontos` | 71 |
| `saldo_gols` | 28 |
| `pontos_casa` | 42 |
| `pontos_fora` | 29 |
| `maior_vitoria_saldo` | 6 |
| `melhor_mes` | `2025-04` |
| `maior_sequencia_invicta` | 10 |

No objeto `respostas` do modelo oficial, os valores devem corresponder a este trecho:

```json
{
  "jogos": 38,
  "pontos": 71,
  "saldo_gols": 28,
  "pontos_casa": 42,
  "pontos_fora": 29,
  "maior_vitoria_saldo": 6,
  "melhor_mes": "2025-04",
  "maior_sequencia_invicta": 10
}
```

A consulta de medição em dezembro de 2024 também deve retornar **8 pontos** nas duas camadas. Esses números são uma conferência calculada a partir dos jogos do City fornecidos na mensagem; os bytes lidos e os Query execution IDs só podem ser preenchidos depois de executar as consultas na sua conta AWS.

## 6. Medir CSV x Parquet particionado

**Porquê:** esta etapa demonstra o ganho de armazenar os dados em formato colunar e particionar por ano e mês. A comparação será feita com a pontuação do Manchester City em dezembro de 2024.

Rode primeiro a consulta na Raw. Ela precisa interpretar o placar, identificar se o City foi mandante ou visitante e calcular os pontos:

```sql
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
```

Depois rode a consulta equivalente na Curated. Aqui, a pontuação já está pronta e o filtro pelas partições restringe a leitura a dezembro de 2024:

```sql
SELECT SUM(pontos) AS pontos_dezembro_2024
FROM datalake_mancity.man_city_matches
WHERE year = '2024'
  AND month = '12';
```

**Os dois resultados precisam ser iguais.** Para cada consulta:

1. Abra a aba **Query stats** no Athena.
2. Anote o valor de **Data scanned** (ou **Data processed**, conforme a interface) em bytes.
3. Abra os detalhes da consulta e copie o respectivo **Query execution ID**.
4. Registre os bytes em `bytes_csv` e `bytes_parquet_particionado` e guarde os IDs em `athena_query_ids` no `entrega.json`.

Também é possível consultar os bytes pela AWS CLI:

```bash
aws athena get-query-execution \
  --query-execution-id ID_DA_CONSULTA_CSV \
  --query 'QueryExecution.Statistics.DataScannedInBytes' \
  --output text

aws athena get-query-execution \
  --query-execution-id ID_DA_CONSULTA_PARQUET \
  --query 'QueryExecution.Statistics.DataScannedInBytes' \
  --output text
```

Inclua pelo menos **3 Query execution IDs** no `entrega.json`. Guarde os IDs das duas consultas de medição e de pelo menos uma consulta de resposta.

**O que explicar no README:** CSV é um formato textual e não colunar; para a consulta Raw, o Athena precisa ler o arquivo e avaliar os campos para encontrar os jogos e calcular os pontos. Parquet organiza os dados por colunas, permitindo ler apenas as informações necessárias. Além disso, o filtro `year = '2024' AND month = '12'` permite o *partition pruning*: partições de outros meses/anos são descartadas antes da leitura. O resultado esperado é que a consulta Curated leia menos bytes.

## 7. Documentar e montar a entrega

A pasta final deve conter os arquivos do `trabalho-modelo/` oficial:

```text
minha-entrega/
├── entrega.json
├── README.md
└── consultas.sql
```

Use `consultas-manchester-city.sql` deste roteiro como base para o `consultas.sql` da entrega. Mantenha os comentários e inclua as consultas/DDL que reproduzem a criação das tabelas e as oito respostas.

No `README.md`, use as seções exigidas pelo enunciado:

- **Arquitetura:** descreva o caminho `CSV no S3 (Raw) → CTAS/Parquet (Clean) → CTAS/Parquet particionado (Curated) → Athena`.
- **Decisões:** explique a escolha por CTAS no Athena, a padronização dos nomes, os tipos de dados, o Parquet/Snappy e as partições `year` e `month`.
- **Comparação CSV x Parquet:** informe a consulta usada, os dois valores de bytes lidos e explique leitura colunar e *partition pruning*.
- **Limpeza:** liste o bucket, database/tabelas e quaisquer outros recursos removidos.

Na justificativa da ferramenta, registre que o CTAS foi escolhido porque as transformações são expressáveis em SQL e a rota é aceita pelo enunciado como alternativa ao Glue Job/Crawler. Se você optar por Glue em vez de CTAS, descreva a execução real que fez — não declare recursos que não utilizou.

## 8. Validar a entrega

Na raiz do repositório da disciplina, execute o validador indicado no trabalho:

```bash
python3 tools/trabalho/trabalho.py validar minha-entrega --disciplina gdbd
```

Corrija os problemas de estrutura ou formato apontados. A autoconferência não garante que as oito respostas estejam matematicamente corretas; confira os resultados e as consultas no Athena.

## 9. Limpeza dos recursos AWS

**Porquê:** remover os arquivos evita manter recursos desnecessários na conta.

Primeiro, no Athena, remova as tabelas e o database:

```sql
DROP TABLE IF EXISTS datalake_mancity.man_city_matches;
DROP TABLE IF EXISTS datalake_mancity.clean_matches;
DROP TABLE IF EXISTS datalake_mancity.raw_premier;
DROP DATABASE IF EXISTS datalake_mancity;
```

Depois, no CloudShell, esvazie e remova o bucket:

```bash
aws s3 rm "s3://$BUCKET" --recursive
aws s3 rb "s3://$BUCKET"
```

Se você criou outros recursos durante tentativas — por exemplo, Glue Jobs, Crawlers ou roles específicas — remova-os também. Registre no README o que foi efetivamente apagado.

**Como saber que terminou:** o bucket não aparece mais no S3 e o database/tabelas do trabalho não aparecem mais no Athena/Glue Data Catalog.

---

## Resumo da arquitetura

```text
CSV original
    │
    ▼
S3 / raw/premier/ + tabela raw_premier (CSV)
    │
    │ Athena CTAS: tipagem, validação e padronização
    ▼
S3 / clean/matches/ + tabela clean_matches (Parquet)
    │
    │ Athena CTAS: perspectiva Manchester City + pontos
    ▼
S3 / curated/man_city_matches/ + tabela man_city_matches
    (Parquet particionado por year e month)
    │
    ▼
8 respostas + comparação Data scanned no Athena
```

**Observação:** o CTAS grava os arquivos no S3 e registra a tabela no catálogo. Os diretórios informados em `external_location` devem estar vazios antes de executar cada CTAS.
