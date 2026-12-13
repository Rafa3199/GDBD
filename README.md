# Trabalho final GDBD — Manchester City FC

## Arquitetura

A camada Raw contém o CSV original de 380 partidas da Premier League 2024/25, armazenado no Amazon S3 em `raw/premier/` e catalogado como `datalake_mancity.raw_premier`.

A camada Clean foi criada com Athena CTAS. Nela, a data foi convertida para `DATE`, os gols para `INTEGER`, os nomes dos times foram padronizados e registros sem data/placar válido foram removidos. O resultado foi gravado em Parquet com compressão Snappy em `clean/matches/` e catalogado como `datalake_mancity.clean_matches`.

A camada Curated foi criada com Athena CTAS a partir da Clean. Ela contém uma linha por partida do Manchester City FC, independentemente de o clube ter atuado como mandante ou visitante. Os gols pró/contra e os pontos são calculados na perspectiva do Manchester City. O resultado foi gravado em Parquet particionado por `year` e `month`, no prefixo `curated/man_city_matches/`, e catalogado como `datalake_mancity.man_city_matches`.

## Decisões

Foi utilizado Athena CTAS para as transformações porque os tratamentos necessários — conversão de tipos, padronização de strings, união dos jogos em casa/fora e cálculo dos pontos — são expressáveis em SQL. O enunciado aceita CTAS como alternativa ao Glue Job/Crawler. A tabela Raw foi catalogada por DDL e as tabelas Clean/Curated foram registradas pelo próprio CTAS.

O formato Parquet foi escolhido por ser colunar e permitir leitura seletiva das colunas. A compressão Snappy reduz o volume armazenado. A Curated foi particionada por ano e mês para permitir que consultas temporais descartem partições que não precisam ser lidas.

## Comparação CSV x Parquet

Consulta comparada: soma dos pontos do Manchester City em dezembro de 2024.

- Resultado na Raw (CSV): **8 pontos**.
- `Data scanned` na Raw: **[PREENCHER]** bytes.
- Resultado na Curated (Parquet particionado): **8 pontos**.
- `Data scanned` na Curated: **[PREENCHER]** bytes.
- Query execution ID da consulta Raw: **[PREENCHER]**.
- Query execution ID da consulta Curated: **[PREENCHER]**.

Os resultados devem ser iguais. A consulta na Raw precisa ler o arquivo textual e calcular os pontos a partir do placar e da condição de mandante/visitante. Na Curated, os pontos já estão calculados. Como o formato é Parquet, o Athena pode ler apenas as colunas necessárias; além disso, o filtro por `year` e `month` permite o *partition pruning*, descartando os demais meses antes da leitura.

## Limpeza

Recursos removidos:

- Bucket S3: **[PREENCHER NOME DO BUCKET]**.
- Prefixos/arquivos removidos: `raw/`, `clean/`, `curated/` e `athena-results/`.
- Database removido: `datalake_mancity`.
- Tabelas removidas: `raw_premier`, `clean_matches` e `man_city_matches`.
- Outros recursos (Glue Jobs/Crawlers/roles), se criados: **[PREENCHER OU INFORMAR QUE NÃO FORAM CRIADOS]**.
