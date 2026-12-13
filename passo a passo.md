# Trabalho final GDBD — Passo a passo AWS: Manchester City FC

> **Como usar este roteiro**
>
> 1. Siga os passos na ordem, trabalhando na sua própria conta AWS.
> 2. A infraestrutura é criada no **Amazon S3, AWS Glue, IAM e Athena**, como no Lab 07.
> 3. Os comandos de terminal ficam nos blocos de preparação e configuração mais longos (CSV, bucket e IAM). A criação dos Crawlers e do Glue Job é feita pelo console AWS.
> 4. O Athena entra depois que Raw e Clean estiverem no Data Catalog: será usado para criar a camada Curated, responder às perguntas e medir os bytes lidos.
>
> **Arquitetura escolhida:** Raw (CSV no S3) → Clean (Glue Job / Parquet) → Curated (Athena CTAS / Parquet particionado). Os Crawlers catalogam Raw e Clean; o CTAS registra automaticamente a tabela Curated no Glue Data Catalog.

**Região AWS:** N. Virginia (`us-east-1`). Use a mesma região durante todo o trabalho.

**Console AWS:** <https://console.aws.amazon.com/>  
**AWS CloudShell:** <https://us-east-1.console.aws.amazon.com/cloudshell/home?region=us-east-1>

O roteiro segue o enunciado: Raw deve conter os 380 jogos; Clean deve corrigir os tipos e retirar jogos sem placar; Curated deve conter uma linha por jogo do Manchester City e ser particionada por `year` e `month`.

---

## 0. Preparar o CSV e definir as variáveis

Você precisa do CSV dos 380 jogos da Premier League 2024/25, com este cabeçalho:

```csv
Date,HomeTeam,AwayTeam,FTHG,FTAG
```

Se já tiver o arquivo `.csv` original, use-o. Não envie uma tabela Markdown com barras `|`: o S3 deve receber um CSV de verdade, separado por vírgulas.

Se precisar gerar o CSV a partir da mesma fonte usada no Lab 07, abra o CloudShell e rode:

```bash
curl -fsSL https://raw.githubusercontent.com/obernardocosta/data/main/football/premier-league/2024-25/en.1.json \
  | python3 -c "
import json,sys,csv
j=json.load(sys.stdin)
w=csv.writer(sys.stdout)
w.writerow(['Date','HomeTeam','AwayTeam','FTHG','FTAG'])
for m in j['matches']:
    ft=(m.get('score') or {}).get('ft') or [None,None]
    w.writerow([m.get('date'),m.get('team1'),m.get('team2'),ft[0],ft[1]])
" > premier.csv
```

Se o CSV estiver no seu computador, no CloudShell use **Actions > Upload file** para enviá-lo. Depois, renomeie-o para `premier.csv`, se necessário.

Confira o cabeçalho e a quantidade de linhas:

```bash
head -n 3 premier.csv
wc -l premier.csv
```

**Como saber que deu certo:** o arquivo tem o cabeçalho indicado e `wc -l` retorna **381** (uma linha de cabeçalho + 380 jogos).

Agora defina as variáveis que serão usadas nos próximos passos:

```bash
export REGION="us-east-1"
export ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
export BUCKET="gdbd-mancity-${ACCOUNT_ID}-$RANDOM"
export DB="datalake_city"
export ROLE="GlueManchesterCityRole"
export JOB="job-city-raw-to-clean"

echo "Bucket: $BUCKET"
echo "Database: $DB"
echo "Role: $ROLE"
```

**Anote o nome do bucket exibido.** Você precisará dele nos parâmetros do Glue Job e no SQL do Athena. O nome precisa ser único globalmente; se a criação do bucket disser que o nome já existe, gere outro valor para `BUCKET` e repita.

## 1. Criar o bucket S3 e carregar a camada Raw

**Porquê:** a camada **Raw** guarda o CSV original, sem corrigir nomes, datas ou placares. Ela é a fonte para reprocessar as demais camadas.

Crie o bucket e envie o arquivo para uma pasta exclusiva da camada Raw:

```bash
aws s3 mb "s3://$BUCKET" --region "$REGION"
aws s3 cp premier.csv "s3://$BUCKET/raw/premier_raw/premier.csv"
```

**No console:**

1. Abra o [Amazon S3](https://console.aws.amazon.com/s3/).
2. Entre no bucket criado.
3. Confira o objeto `raw/premier_raw/premier.csv`.

A estrutura do bucket será construída ao longo do trabalho. Ao final, ela deverá se parecer com isto:

```text
s3://SEU-BUCKET/
├── raw/
│   └── premier_raw/
│       └── premier.csv
├── scripts/
│   └── raw_to_clean.py
├── clean/
│   └── premier_clean/
├── curated/
│   └── manchester_city/
└── athena-results/
```

**Como saber que deu certo:** o arquivo `premier.csv` aparece no caminho `raw/premier_raw/` do bucket.

## 2. Criar o database no Glue Data Catalog

**Porquê:** o database agrupa as tabelas Raw, Clean e Curated no catálogo que será usado pelo Athena.

**No console:**

1. Abra o [AWS Glue](https://console.aws.amazon.com/glue/), na região `us-east-1`.
2. No menu lateral, entre em **Data Catalog > Databases**.
3. Clique em **Add database**.
4. Em **Name**, informe `datalake_city`.
5. Clique em **Create database**.

**Como saber que deu certo:** `datalake_city` aparece na lista de databases.

<details>
<summary>Prefere o terminal? Criar o database com AWS CLI</summary>

```bash
aws glue create-database --database-input "{\"Name\":\"$DB\"}"
```

</details>

## 3. Criar a role e as permissões IAM para Glue

**Porquê:** o Glue precisa de uma role que permita ao serviço assumir a identidade e ler o CSV da Raw, gravar os arquivos Parquet na Clean e executar o Crawler. A política abaixo limita o acesso S3 ao bucket deste trabalho.

No CloudShell, crie a trust policy e a role:

```bash
cat > glue-trust.json <<'JSON'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {"Service": "glue.amazonaws.com"},
      "Action": "sts:AssumeRole"
    }
  ]
}
JSON

if ! aws iam get-role --role-name "$ROLE" >/dev/null 2>&1; then
  aws iam create-role \
    --role-name "$ROLE" \
    --assume-role-policy-document file://glue-trust.json
fi

aws iam attach-role-policy \
  --role-name "$ROLE" \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole
```

Agora crie uma política de acesso S3 para o bucket deste trabalho:

```bash
cat > city-s3-access.json <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "BucketAccess",
      "Effect": "Allow",
      "Action": [
        "s3:ListBucket",
        "s3:GetBucketLocation",
        "s3:ListBucketMultipartUploads"
      ],
      "Resource": "arn:aws:s3:::$BUCKET"
    },
    {
      "Sid": "ObjectAccess",
      "Effect": "Allow",
      "Action": [
        "s3:GetObject",
        "s3:PutObject",
        "s3:DeleteObject",
        "s3:AbortMultipartUpload",
        "s3:ListMultipartUploadParts"
      ],
      "Resource": "arn:aws:s3:::$BUCKET/*"
    }
  ]
}
JSON

aws iam put-role-policy \
  --role-name "$ROLE" \
  --policy-name ManchesterCityS3Access \
  --policy-document file://city-s3-access.json

sleep 15
```

**Como saber que deu certo:**

1. Abra o [IAM](https://console.aws.amazon.com/iam/) > **Roles**.
2. Entre em `GlueManchesterCityRole`.
3. Em **Permissions**, confira a política gerenciada `AWSGlueServiceRole` e a política em linha `ManchesterCityS3Access`.
4. Em **Trust relationships**, confira que o serviço `glue.amazonaws.com` pode assumir a role.

> Se a conta não permitir criar roles ou políticas IAM, a execução do Glue poderá ser bloqueada. O enunciado prevê uma rota alternativa com CTAS no Athena para Clean e Curated; nesse cenário, registre a restrição e a justificativa no README. Não remova políticas de outras aulas.

## 4. Catalogar a camada Raw com um Glue Crawler

**Porquê:** o Crawler lê a estrutura do CSV no S3 e registra a tabela `premier_raw` no Glue Data Catalog. Assim, o Athena consegue consultar a camada original.

**No console:**

1. Abra o [AWS Glue](https://console.aws.amazon.com/glue/).
2. No menu lateral, entre em **Data Catalog > Crawlers** e clique em **Create crawler**.
3. **Name:** `crawler-city-raw`. Avance.
4. Em **Data source**, clique em **Add a data source**, escolha **S3** e informe:
   `s3://SEU-BUCKET/raw/premier_raw/`
   Substitua `SEU-BUCKET` pelo nome definido no passo 0. Confirme e avance.
5. Em **IAM role**, escolha `GlueManchesterCityRole`.
6. Em **Target database**, escolha `datalake_city`.
7. Deixe o agendamento como **On demand**.
8. Revise e clique em **Create crawler**.
9. Na lista de Crawlers, selecione `crawler-city-raw` e clique em **Run**.
10. Aguarde o estado voltar para **Ready**.

**Como saber que deu certo:** em **Data Catalog > Tables**, dentro do database `datalake_city`, aparece a tabela `premier_raw`.

Valide no Athena mais adiante, depois de configurar o local dos resultados. A tabela deve ter cinco colunas correspondentes ao CSV: `date`, `hometeam`, `awayteam`, `fthg` e `ftag` (os nomes podem aparecer em letras minúsculas no catálogo).

<details>
<summary>Prefere o terminal? Criar e executar o Crawler com AWS CLI</summary>

```bash
aws glue create-crawler \
  --name crawler-city-raw \
  --role "arn:aws:iam::${ACCOUNT_ID}:role/$ROLE" \
  --database-name "$DB" \
  --targets "{\"S3Targets\":[{\"Path\":\"s3://$BUCKET/raw/premier_raw/\"}]}"

aws glue start-crawler --name crawler-city-raw
aws glue get-crawler --name crawler-city-raw --query 'Crawler.State'
```

</details>

## 5. Transformar Raw → Clean com um Glue Job

**Porquê:** a camada **Clean** padroniza os nomes dos times, transforma a data em `date`, os gols em inteiros, remove linhas sem data/placar e grava o resultado em Parquet.

### 5a. Preparar o script PySpark e enviá-lo ao S3

No CloudShell, crie o script `raw_to_clean.py`:

```bash
cat > raw_to_clean.py <<'PY'
import sys
from pyspark.context import SparkContext
from awsglue.context import GlueContext
from awsglue.utils import getResolvedOptions
from pyspark.sql import functions as F

args = getResolvedOptions(sys.argv, ["INPUT", "OUTPUT"])

sc = SparkContext.getOrCreate()
glue_context = GlueContext(sc)
spark = glue_context.spark_session

# Lê o CSV original sem inferência automática de tipos.
raw = spark.read.option("header", True).option("inferSchema", False).csv(args["INPUT"])

# Padroniza nomes e tipos. Espaços repetidos nos nomes dos clubes viram um só.
clean = raw.select(
    F.to_date(F.trim(F.col("Date")), "yyyy-MM-dd").alias("data"),
    F.regexp_replace(F.trim(F.col("HomeTeam")), r"\s+", " ").alias("mandante"),
    F.regexp_replace(F.trim(F.col("AwayTeam")), r"\s+", " ").alias("visitante"),
    F.trim(F.col("FTHG")).cast("int").alias("gols_mandante"),
    F.trim(F.col("FTAG")).cast("int").alias("gols_visitante")
).filter(
    F.col("data").isNotNull()
    & F.col("mandante").isNotNull()
    & F.col("visitante").isNotNull()
    & (F.col("mandante") != "")
    & (F.col("visitante") != "")
    & F.col("gols_mandante").isNotNull()
    & F.col("gols_visitante").isNotNull()
)

clean.write.mode("overwrite").option("compression", "snappy").parquet(args["OUTPUT"])
PY

aws s3 cp raw_to_clean.py "s3://$BUCKET/scripts/raw_to_clean.py"
```

**Como saber que deu certo:** em S3, o objeto `scripts/raw_to_clean.py` aparece no bucket.

### 5b. Criar e executar o Glue Job no console

1. No [AWS Glue](https://console.aws.amazon.com/glue/), abra **ETL jobs** (ou **Jobs**) > **Script editor**.
2. Escolha o mecanismo **Spark** e clique em **Create script** (ou **Start fresh**).
3. Apague o código de exemplo e cole o conteúdo de `raw_to_clean.py`. Para exibir o arquivo no CloudShell, use `cat raw_to_clean.py`.
4. Abra **Job details** e configure:

   | Campo | Valor |
   |---|---|
   | Name | `job-city-raw-to-clean` |
   | IAM Role | `GlueManchesterCityRole` |
   | Glue version | `Glue 4.0` |
   | Worker type | `G.1X` |
   | Requested number of workers | `2` |

5. Em **Advanced properties > Job parameters**, adicione estes parâmetros. Troque `SEU-BUCKET` pelo bucket real:

   | Key | Value |
   |---|---|
   | `--INPUT` | `s3://SEU-BUCKET/raw/premier_raw/` |
   | `--OUTPUT` | `s3://SEU-BUCKET/clean/premier_clean/` |

6. Clique em **Save** e depois em **Run**.
7. Abra a aba **Runs** e aguarde o estado **Succeeded**.

**Como saber que deu certo:** a execução do Glue Job está como `Succeeded` e o S3 contém arquivos `.parquet` em `clean/premier_clean/`.

> Não avance para o Crawler Clean antes de o Job terminar. Se o Crawler executar antes de os Parquet existirem, não encontrará a tabela/estrutura esperada.

<details>
<summary>Prefere o terminal? Criar e executar o Glue Job com AWS CLI</summary>

```bash
aws glue create-job \
  --name "$JOB" \
  --role "arn:aws:iam::${ACCOUNT_ID}:role/$ROLE" \
  --glue-version "4.0" \
  --number-of-workers 2 \
  --worker-type G.1X \
  --command "Name=glueetl,ScriptLocation=s3://$BUCKET/scripts/raw_to_clean.py,PythonVersion=3"

RUN_ID=$(aws glue start-job-run \
  --job-name "$JOB" \
  --arguments "{\"--INPUT\":\"s3://$BUCKET/raw/premier_raw/\",\"--OUTPUT\":\"s3://$BUCKET/clean/premier_clean/\"}" \
  --query 'JobRunId' --output text)

echo "Glue Job Run ID: $RUN_ID"
aws glue get-job-run --job-name "$JOB" --run-id "$RUN_ID" --query 'JobRun.JobRunState'
aws s3 ls "s3://$BUCKET/clean/premier_clean/"
```

</details>

## 6. Catalogar a camada Clean com outro Glue Crawler

**Porquê:** a Clean agora contém dados padronizados em Parquet. O Crawler registra os nomes e tipos das colunas no Glue Data Catalog para o Athena consultar essa camada.

**No console:**

1. No AWS Glue, entre em **Data Catalog > Crawlers** e clique em **Create crawler**.
2. **Name:** `crawler-city-clean`. Avance.
3. Em **Data source**, escolha **S3** e informe a pasta:
   `s3://SEU-BUCKET/clean/premier_clean/`
4. Em **IAM role**, escolha `GlueManchesterCityRole`.
5. Em **Target database**, escolha `datalake_city`.
6. Deixe **Crawler schedule** como **On demand** e crie o Crawler.
7. Selecione `crawler-city-clean` e clique em **Run**.
8. Aguarde o estado voltar para **Ready**.

**Como saber que deu certo:** em **Data Catalog > Tables**, aparece a tabela `premier_clean` no database `datalake_city`, com as colunas:

| Coluna | Tipo esperado |
|---|---|
| `data` | `date` |
| `mandante` | `string` |
| `visitante` | `string` |
| `gols_mandante` | `int` |
| `gols_visitante` | `int` |

<details>
<summary>Prefere o terminal? Criar e executar o Crawler Clean com AWS CLI</summary>

```bash
aws glue create-crawler \
  --name crawler-city-clean \
  --role "arn:aws:iam::${ACCOUNT_ID}:role/$ROLE" \
  --database-name "$DB" \
  --targets "{\"S3Targets\":[{\"Path\":\"s3://$BUCKET/clean/premier_clean/\"}]}"

aws glue start-crawler --name crawler-city-clean
aws glue get-crawler --name crawler-city-clean --query 'Crawler.State'
```

</details>

## 7. Criar a camada Curated: uma linha por jogo do Manchester City

**Porquê:** a camada **Curated** transforma a perspectiva do jogo (mandante × visitante) na perspectiva do clube. Cada linha passa a mostrar os gols feitos e sofridos pelo Manchester City, independentemente de jogar em casa ou fora.

A Curated será criada com **CTAS no Athena**, gravada em Parquet e particionada por `year` e `month`. O CTAS também registra a tabela no Glue Data Catalog.

### 7a. Configurar o local de resultados do Athena

1. Abra o [Amazon Athena](https://console.aws.amazon.com/athena/) na região `us-east-1`.
2. Entre no **Query editor**.
3. Abra **Settings > Manage**.
4. Em **Query result location**, informe `s3://SEU-BUCKET/athena-results/`.
5. Clique em **Save**.

Esse caminho guarda os resultados das consultas. Ele é separado de `curated/manchester_city/`, que armazenará a tabela final.

### 7b. Executar o CTAS da Curated

No Query editor, selecione o database `datalake_city` e execute o SQL abaixo, substituindo `SEU-BUCKET` pelo bucket real:

```sql
CREATE TABLE datalake_city.manchester_city
WITH (
    format = 'PARQUET',
    write_compression = 'SNAPPY',
    external_location = 's3://SEU-BUCKET/curated/manchester_city/',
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
    FROM datalake_city.premier_clean
    WHERE mandante = 'Manchester City FC'

    UNION ALL

    -- Manchester City como visitante: os gols do visitante são os gols do City.
    SELECT
        data,
        mandante AS adversario,
        false AS casa,
        gols_visitante AS gols_pro,
        gols_mandante AS gols_contra
    FROM datalake_city.premier_clean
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
```

**Atenção:** as colunas de partição (`year` e `month`) precisam ser as últimas colunas do `SELECT`. O prefixo de destino `curated/manchester_city/` deve estar vazio antes da criação. Se estiver repetindo o CTAS, remova a tabela antiga do catálogo e esvazie o prefixo S3 antes de executar novamente.

**Como saber que deu certo:**

- A tabela `manchester_city` aparece no database `datalake_city` no Athena e no Glue Data Catalog.
- O bucket contém arquivos Parquet em `curated/manchester_city/`.
- Dentro do prefixo Curated, há partições em caminhos como `year=2024/month=08/`.

### 7c. Validar a camada Curated

Execute estas consultas no Athena:

```sql
SELECT COUNT(*) AS jogos_do_clube
FROM datalake_city.manchester_city;

SELECT *
FROM datalake_city.manchester_city
ORDER BY data;

SELECT casa, COUNT(*) AS quantidade
FROM datalake_city.manchester_city
GROUP BY casa;

SELECT year, month, COUNT(*) AS jogos, SUM(pontos) AS pontos
FROM datalake_city.manchester_city
GROUP BY year, month
ORDER BY year, month;
```

**Resultado esperado:** 38 linhas na tabela `manchester_city`, uma por partida do Manchester City na temporada.

## 8. Responder às oito perguntas usando Athena

**Porquê:** a Curated já está na perspectiva do Manchester City. Portanto, as consultas não precisam recalcular mandante/visitante: usam diretamente `gols_pro`, `gols_contra`, `pontos` e `casa`.

No Athena, execute as oito consultas da seção **4** do arquivo `consultas-manchester-city-aws.sql`. Copie os resultados para o campo `respostas` do `entrega.json` oficial.

| Chave | Significado |
|---|---|
| `jogos` | Quantidade de partidas do City |
| `pontos` | Pontuação total da temporada |
| `saldo_gols` | Gols pró menos gols contra |
| `pontos_casa` | Pontos nos jogos em que o City foi mandante |
| `pontos_fora` | Pontos nos jogos em que o City foi visitante |
| `maior_vitoria_saldo` | Maior diferença de gols em uma vitória |
| `melhor_mes` | Mês com mais pontos (`AAAA-MM`); em empate, o mês mais antigo |
| `maior_sequencia_invicta` | Maior quantidade de partidas consecutivas sem derrota |

**Resultados esperados para conferência, calculados sobre os jogos fornecidos:**

| Chave | Resultado |
|---|---:|
| `jogos` | 38 |
| `pontos` | 71 |
| `saldo_gols` | 28 |
| `pontos_casa` | 42 |
| `pontos_fora` | 29 |
| `maior_vitoria_saldo` | 6 |
| `melhor_mes` | `2025-04` |
| `maior_sequencia_invicta` | 10 |

A soma de pontos do Manchester City em dezembro de 2024, usada na etapa de medição, é **8 pontos**.

## 9. Medir CSV × Parquet particionado

**Porquê:** esta etapa demonstra, com o campo **Data scanned** do Athena, a diferença de leitura entre o CSV original e a Curated em Parquet particionado.

Será usada a mesma pergunta nas duas tabelas: **quantos pontos o Manchester City conquistou em dezembro de 2024?** As duas consultas precisam retornar `8`.

### 9a. Executar a consulta sobre Raw (CSV)

No Athena, execute a consulta **9.1** do arquivo `consultas-manchester-city-aws.sql`. Ela lê o CSV, identifica o Manchester City como mandante ou visitante e calcula os pontos a partir do placar.

Depois da execução:

1. Abra os detalhes da consulta ou a aba **Query stats**.
2. Anote o campo **Data scanned**.
3. Copie o **Query execution ID**.

### 9b. Executar a mesma pergunta sobre Curated (Parquet particionado)

Execute a consulta **9.2** do mesmo arquivo SQL. Ela soma `pontos` e filtra diretamente `year = '2024'` e `month = '12'`.

Depois da execução, anote novamente **Data scanned** e o **Query execution ID**.

**Como saber que deu certo:** as duas consultas retornam `8`, mas a consulta na Curated deve ler menos dados. Isso ocorre porque Parquet é colunar e comprimido, e o filtro de partição permite ao Athena ignorar os meses/anos que não precisam ser lidos (*partition pruning*).

Guarde os dois valores de bytes e os IDs das consultas. O enunciado exige no mínimo três IDs no campo `athena_query_ids`; use também IDs das consultas de respostas/validações.

Para conferir os bytes por CLI, substitua `ID-DA-CONSULTA` pelo ID registrado no Athena:

```bash
aws athena get-query-execution \
  --query-execution-id ID-DA-CONSULTA \
  --query 'QueryExecution.Statistics.DataScannedInBytes'
```

## 10. Documentar e validar a entrega

A pasta final precisa conter os arquivos do modelo oficial do trabalho:

```text
minha-entrega/
├── entrega.json
├── README.md
└── consultas.sql
```

- **`entrega.json`:** identificação, oito respostas, `athena_query_ids`, `bytes_csv` e `bytes_parquet_particionado`. Use a estrutura do modelo oficial; não invente campos diferentes.
- **`README.md`:** inclua as seções **Arquitetura**, **Decisões**, **Comparação CSV x Parquet** e **Limpeza**. O arquivo `README-manchester-city-aws-template.md` preparado junto deste roteiro pode servir de base.
- **`consultas.sql`:** coloque todas as consultas executadas e os DDLs/CTAS usados, com comentários. Use o arquivo `consultas-manchester-city-aws.sql` como base e acrescente consultas extras que tenha executado.

Antes de entregar, rode a autoconferência no repositório oficial da disciplina:

```bash
python3 tools/trabalho/trabalho.py validar minha-entrega --disciplina gdbd
```

A autoconferência verifica formato e estrutura, mas não garante que as respostas de negócio estejam certas. Compare-as com os resultados esperados da seção 8.

## 11. Limpeza dos recursos AWS

**Porquê:** o trabalho pede a remoção dos recursos ao final. O Glue Job é o componente com custo de computação mais relevante; o Athena cobra conforme os dados lidos.

Faça a limpeza somente depois de salvar o README, as respostas, os IDs e os bytes medidos.

### 11a. Apagar os Crawlers, o Glue Job, as tabelas e o database

No console AWS Glue:

1. Em **Data Catalog > Crawlers**, exclua `crawler-city-raw` e `crawler-city-clean`.
2. Em **ETL jobs**, exclua `job-city-raw-to-clean`.
3. Em **Data Catalog > Tables**, exclua `premier_raw`, `premier_clean` e `manchester_city`.
4. Em **Data Catalog > Databases**, exclua `datalake_city`.

### 11b. Esvaziar e apagar o bucket

No CloudShell:

```bash
aws s3 rm "s3://$BUCKET" --recursive
aws s3 rb "s3://$BUCKET"
```

Isso também remove os arquivos de resultados do Athena e os scripts que foram colocados no bucket.

### 11c. Remover a role IAM criada para este trabalho

Como a role deste roteiro é exclusiva (`GlueManchesterCityRole`), remova a política em linha, desanexe a política gerenciada e apague a role:

```bash
aws iam delete-role-policy \
  --role-name "$ROLE" \
  --policy-name ManchesterCityS3Access

aws iam detach-role-policy \
  --role-name "$ROLE" \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole

aws iam delete-role --role-name "$ROLE"
```

**Como saber que terminou:** o bucket não aparece mais no S3; os Crawlers e o Job não aparecem no Glue; o database e suas tabelas não aparecem no Data Catalog; e a role não aparece mais no IAM.

No README, liste explicitamente o bucket, os dois Crawlers, o Glue Job, as três tabelas, o database, a role e os resultados do Athena que foram apagados.

---

## Resumo da arquitetura construída

```text
CSV original
    |
    v
S3 / raw/premier_raw/  -------- Glue Crawler --------> Glue Catalog: premier_raw
    |
    | Glue Job (PySpark: tipos, nomes, filtros)
    v
S3 / clean/premier_clean/ ----- Glue Crawler --------> Glue Catalog: premier_clean
    |
    | Athena CTAS (visão do Manchester City)
    v
S3 / curated/manchester_city/ (Parquet + year/month)
    |
    v
Glue Data Catalog: manchester_city
    |
    v
Athena: 8 respostas + comparação Data scanned
```
