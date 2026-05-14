# Replicação — Valor da terra, cadastro rural e função social da propriedade no Brasil

Repositório de replicação do artigo sobre valor da terra, cadastro rural e função social da propriedade no Brasil. Reúne o script mestre, as bases de entrada efetivamente utilizadas, as bases intermediárias geradas pelo pipeline, os principais resultados estatísticos e as figuras do trabalho.

O repositório foi montado com o objetivo duplo de permitir auditoria do desenho empírico e a reexecução integral do pipeline a partir das fontes originais.

## Objetivo substantivo

O trabalho confronta três famílias de preços da terra rural no Brasil em escala municipal:

1. **VTI/VTN INCRA**, derivado das planilhas de valor de terra nua publicadas pelo INCRA;
2. **VTN fiscal**, extraído das tabelas fiscais usadas na apuração do ITR e em sistemas correlatos;
3. **Valor de produção por hectare**, construído a partir da PAM/IBGE (SIDRA) e contrastado com as estimativas anteriores.

O exercício discute a aderência dos preços administrativos ao valor produtivo da terra e os efeitos práticos dessa aderência para a operacionalização da função social da propriedade rural e para a política de cadastro.

## Desenho empírico

O pipeline produz três conjuntos de objetos analíticos:

- **Painel municipal INCRA** (2017, 2022, 2024), no formato `panel_incra.csv`, com VTI INCRA por hectare, valor de produção agropecuária por hectare e controles macrofiscais.
- **Recorte transversal 2023** (`cross_2023_fiscal.csv` e `cross_2023_all.csv`), que cruza a proxy 2023 do VTI INCRA com o VTN fiscal por classe de aptidão e com o valor de produção PAM/IBGE.
- **Painel público SIDRA** (`painel_publico_sidra.csv`), que serve de base para o cálculo de valor de produção por hectare e dos controles macroeconômicos municipais.

Sobre essas bases o script estima:

- modelos OLS pooled e efeitos fixos municipais e temporais (Bloco A);
- modelos transversais 2023 confrontando VTN fiscal e VTN INCRA (Bloco B);
- diagnósticos espaciais (Moran I) e um modelo SAR de referência, quando os pacotes espaciais estão disponíveis.

## Fontes de dados

- **VTN INCRA** — planilha original `data_raw/VTN INCRA.xlsx`. Anos observados: 2017, 2022 e 2024. Unidade: municípios brasileiros.
- **VTN fiscal** — planilha original `data_raw/VTN Fiscal.xlsx`. Base 2023 por classe de aptidão (lavoura boa, regular, restrita, pastagem plantada, silvicultura/pastagem natural, preservação) e médias produtivas por hectare.
- **SIDRA/IBGE** — baixado em tempo de execução pelo pacote `sidrar`. Cobre Produção Agrícola Municipal (PAM), Produto Interno Bruto dos Municípios e Valor Adicionado Bruto setorial.

O acesso ao SIDRA depende de conexão de rede no momento da execução. Os resultados consolidados estão preservados em `data_processed/painel_publico_sidra.csv`, `data_processed/painel_pam.csv`, `data_processed/painel_pib_raw.csv` e `data_processed/painel_pib_ctrl.csv` para garantir a reprodutibilidade quando o serviço SIDRA estiver indisponível.

## Estrutura de pastas

```
.
├── README.md
├── LICENSE
├── CITATION.cff
├── .zenodo.json
├── .gitignore
├── code/
│   └── script_terra_execucao_v9.R       # script mestre
├── data_raw/
│   ├── VTN INCRA.xlsx                   # planilha original INCRA
│   └── VTN Fiscal.xlsx                  # planilha original fiscal
├── data_processed/
│   ├── panel_incra.csv                  # painel municipal INCRA
│   ├── panel_incra_winsor.csv           # versão winsorizada
│   ├── panel_incra_differences.csv      # primeiras diferenças
│   ├── cross_2023_all.csv               # transversal 2023, base ampla
│   ├── cross_2023_fiscal.csv            # transversal 2023, com fiscal
│   ├── painel_publico_sidra.csv         # painel SIDRA consolidado
│   ├── painel_pam.csv                   # PAM municipal
│   ├── painel_pib_raw.csv               # PIB municipal cru
│   ├── painel_pib_ctrl.csv              # controles macrofiscais
│   ├── vti_incra_obs.csv                # VTI INCRA observado
│   ├── vti_incra_proxy_2023.csv         # proxy 2023 interpolada
│   ├── vtn_fiscal_long.csv              # VTN fiscal em formato long
│   ├── vtn_fiscal_wide.csv              # VTN fiscal em formato wide
│   ├── dicionario_municipios_incra.csv  # tabela de equivalência INCRA-IBGE
│   └── base_espacial.gpkg               # malha municipal usada no SAR
├── results/
│   ├── cobertura_geral.csv              # cobertura final por base
│   ├── modelos_bloco_a_coeficientes.csv # coeficientes Bloco A
│   ├── modelos_bloco_b_coeficientes.csv # coeficientes Bloco B
│   ├── modelos_bloco_a.html             # tabela formatada A
│   ├── modelos_bloco_b.html             # tabela formatada B
│   ├── modelos_bloco_a.tex              # versão LaTeX A
│   ├── modelos_bloco_b.tex              # versão LaTeX B
│   ├── descritiva_panel_incra.csv       # estatísticas descritivas painel
│   ├── descritiva_cross_2023.csv        # estatísticas descritivas 2023
│   ├── correlacao_panel_incra.csv       # matriz de correlação
│   ├── selection_summary_2023.csv       # sumário do recorte 2023
│   ├── moran.csv                        # estatísticas de Moran I
│   └── modelo_sar.txt                   # saída textual do SAR
├── figures/
│   ├── correlacao_panel_incra.png
│   ├── hist_gap_incra_fund.png
│   ├── mapa_gap_incra_fund.png
│   └── scatter_vti_vs_vprod.png
├── logs/
│   ├── log_execucao.txt                 # log saneado
│   └── resumo_execucao.txt              # resumo saneado
└── docs/
    ├── data_dictionary.md
    └── replication_notes.md
```

## Instruções de replicação

1. Instale R 4.3 ou superior.
2. Clone este repositório.
3. Abra um terminal na raiz do repositório. O script usa `getwd()` como ponto de referência, então é importante executar a partir da raiz.
4. Garanta a presença das planilhas originais em `data_raw/`. O script aceita as duas formas usuais de nomeação (`VTN INCRA.xlsx`/`VTN_INCRA.xlsx` e `VTN Fiscal.xlsx`/`VTN_Fiscal.xlsx`).
5. Pacotes R obrigatórios: `sidrar`, `dplyr`, `tidyr`, `stringr`, `purrr`, `data.table`, `janitor`, `rlang`, `readr`, `readxl`, `writexl`, `ggplot2`, `corrplot`, `fixest`, `broom`, `modelsummary`, `knitr`, `kableExtra`.
6. Pacotes opcionais (para o bloco espacial): `geobr`, `sf`, `spdep`, `spatialreg`, `stringdist`. Sem eles o pipeline continua, mas o Moran I e o SAR não são gerados.
7. Execute o script:

   ```r
   source("code/script_terra_execucao_v9.R")
   ```

   O script cria a pasta interna `projeto_terra_execucao_v9/` e replica a estrutura `dados_brutos/`, `dados_tratados/`, `resultados/`, `figuras/`, `tabelas/` e `logs/`. O conteúdo final coincide com o que está em `data_processed/`, `results/`, `figures/` e `logs/`.

8. Para reaproveitar as bases já consolidadas sem refazer o download SIDRA, copie o conteúdo de `data_processed/` para `projeto_terra_execucao_v9/dados_tratados/` antes da execução. O script detecta artefatos existentes e pula etapas reproduzíveis.

## Arquivos principais de entrada e saída

**Entrada obrigatória**

- `data_raw/VTN INCRA.xlsx`
- `data_raw/VTN Fiscal.xlsx`

**Saídas centrais para o artigo**

- `data_processed/panel_incra.csv`
- `data_processed/cross_2023_fiscal.csv`
- `data_processed/painel_publico_sidra.csv`
- `results/modelos_bloco_a_coeficientes.csv`
- `results/modelos_bloco_b_coeficientes.csv`
- `results/cobertura_geral.csv`
- `results/moran.csv`
- `results/modelo_sar.txt`
- `figures/scatter_vti_vs_vprod.png`
- `figures/mapa_gap_incra_fund.png`

## Limitações remanescentes dos dados

- O VTI INCRA é observado em anos discretos (2017, 2022 e 2024). A proxy 2023 utilizada no recorte transversal é interpolada e está identificada como tal em `data_processed/vti_incra_proxy_2023.csv`.
- O VTN fiscal traz lacunas de cobertura: o módulo de cruzamento gera `results/vtn_fiscal_nao_casados.csv` e `vtn_fiscal_sugestoes.csv` com as inconsistências de nomenclatura municipal. Estes arquivos não foram publicados aqui porque tratam de auditoria interna; quem precisar pode regerá-los a partir do script.
- A análise espacial depende de pacotes que nem sempre estão disponíveis em todos os ambientes. Quando indisponíveis, o pipeline preserva os blocos não espaciais e registra o status em `logs/log_execucao.txt`.
- A cobertura final está documentada em `results/cobertura_geral.csv`. Há diferenças relevantes de unidades municipais cobertas entre INCRA (5.571), VTN fiscal (2.640) e SIDRA (5.571), e isso deve ser considerado em qualquer reexecução comparativa.

## Aviso sobre logs

Os logs em `logs/` foram saneados. Caminhos absolutos do tipo `C:\Users\...` foram substituídos por placeholders genéricos (`<PROJECT_DIR>`, `<PROJECT_ROOT>`, `<USER_HOME>`) e o nome de usuário do computador onde o pipeline foi originalmente executado foi removido. O conteúdo de auditoria — sequência de módulos, tempos de execução, UF por UF do download SIDRA, decisões do mapeamento INCRA e estatísticas finais — está preservado.

## Citação

Se este repositório for usado em trabalho acadêmico, cite-o conforme descrito em `CITATION.cff`. A integração com Zenodo fica preparada por meio de `.zenodo.json`; o DOI será gerado no primeiro arquivamento formal do repositório. Quando o DOI estiver disponível, esta seção será atualizada.

Sugestão de citação textual provisória:

> Noronha, G. S. (2026). *Replicação — Valor da terra, cadastro rural e função social da propriedade no Brasil* (v1.0.0) [Repositório de replicação]. Disponível em GitHub.

## Licença

O código é distribuído sob licença MIT, conforme `LICENSE`. As bases de dados originais e os resultados derivados seguem as licenças e condições de uso das fontes primárias — INCRA, Receita Federal e IBGE. Cabe ao usuário observar essas condições no reuso.
