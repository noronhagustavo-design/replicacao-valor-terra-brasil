# Dicionário de dados

Este dicionário cobre as três bases que sustentam o exercício empírico do artigo. Outras bases em `data_processed/` são intermediárias e seguem a mesma convenção de nomenclatura.

## Convenções

- `cod_mun` é o código IBGE de 7 dígitos do município.
- `ano` é o ano civil de referência.
- Variáveis em logaritmo natural recebem o prefixo `log_`.
- Variáveis prefixadas com `gap_` são razões de log: `gap_x_y = log(x) - log(y)`. Interpretam-se como o gap percentual aproximado entre dois valores de referência.
- Variáveis monetárias estão em reais correntes do ano de referência, salvo indicação contrária.
- Variáveis com sufixo `_w` são versões winsorizadas (1% em cada cauda).

---

## panel_incra.csv

Painel municipal com observações INCRA do VTI/VTN e controles macroeconômicos.

| Campo | Descrição |
|---|---|
| Unidade de observação | município-ano |
| Chaves | `cod_mun`, `ano` |
| Período | 2017, 2022 e 2024 |
| Cobertura | 5.571 municípios; 16.528 observações totais |

| Variável | Significado |
|---|---|
| `cod_mun` | Código IBGE do município |
| `ano` | Ano observado do VTI INCRA |
| `vti_incra_ha` | Valor de terra nua INCRA por hectare (R$/ha) |
| `nome_municipio` | Nome do município |
| `uf_sigla` | Sigla da UF |
| `uf_num` | Código numérico da UF |
| `regiao` | Macrorregião (Norte, Nordeste, Sudeste, Sul, Centro-Oeste) |
| `vbp_agro` | Valor bruto da produção agrícola municipal (PAM/IBGE) |
| `area_agro` | Área agrícola total municipal (PAM/IBGE) |
| `pib_total_ctrl` | PIB total municipal usado como controle (interpolado nos anos sem observação direta) |
| `vab_agro_ctrl` | Valor adicionado bruto do agro municipal, controle |
| `share_agro_pib_ctrl` | Participação do VAB agro no PIB total |
| `vprod_ha` | Valor da produção agrícola por hectare (R$/ha), `vbp_agro / area_agro` |
| `log_vti_incra_ha` | Logaritmo natural de `vti_incra_ha` |
| `log_vprod_ha` | Logaritmo natural de `vprod_ha` |
| `gap_incra_fund` | `log_vti_incra_ha - log_vprod_ha` |
| `log_pib_total_ctrl` | Logaritmo de `pib_total_ctrl` |

---

## cross_2023_fiscal.csv

Recorte transversal 2023 cruzando a proxy interpolada do VTI INCRA, o VTN fiscal por classe de aptidão e o valor de produção PAM/IBGE.

| Campo | Descrição |
|---|---|
| Unidade de observação | município |
| Chave | `cod_mun` |
| Período | 2023 |
| Cobertura | 2.640 municípios com VTN fiscal disponível |

| Variável | Significado |
|---|---|
| `cod_mun` | Código IBGE do município |
| `ano` | Sempre 2023 |
| `vbp_agro` | Valor bruto da produção agrícola, 2023 |
| `area_agro` | Área agrícola total, 2023 |
| `pib_total_ctrl` | PIB total municipal (controle) |
| `vab_agro_ctrl` | VAB agropecuário (controle) |
| `share_agro_pib_ctrl` | Participação do VAB agro no PIB |
| `vti_incra_2023_interp_ha` | Proxy interpolada do VTI INCRA 2023 (R$/ha) |
| `uf_sigla`, `uf_num`, `regiao` | Identificação geográfica |
| `lavoura_aptidao_boa` | VTN fiscal — lavoura aptidão boa (R$/ha) |
| `lavoura_aptidao_regular` | VTN fiscal — lavoura aptidão regular |
| `lavoura_aptidao_restrita` | VTN fiscal — lavoura aptidão restrita |
| `pastagem_plantada` | VTN fiscal — pastagem plantada |
| `silvicultura_ou_pastagem_natural` | VTN fiscal — silvicultura/pastagem natural |
| `preservacao_fauna_e_flora` | VTN fiscal — preservação |
| `vtn_fiscal_media_produtiva_ha` | Média ponderada das classes produtivas |
| `vprod_ha` | Valor da produção por hectare |
| `log_vprod_ha` | Logaritmo de `vprod_ha` |
| `log_vti_incra_2023_interp_ha` | Logaritmo da proxy 2023 |
| `log_vtn_lavoura_boa_ha` | Logaritmo de `lavoura_aptidao_boa` |
| `log_vtn_pastagem_ha` | Logaritmo de `pastagem_plantada` |
| `log_vtn_media_produtiva_ha` | Logaritmo de `vtn_fiscal_media_produtiva_ha` |
| `gap_incra_fund_2023` | `log_vti_incra_2023_interp_ha - log_vprod_ha` |
| `gap_fiscal_lavoura_incra` | `log_vtn_lavoura_boa_ha - log_vti_incra_2023_interp_ha` |
| `gap_fiscal_lavoura_fund` | `log_vtn_lavoura_boa_ha - log_vprod_ha` |
| `gap_fiscal_pastagem_incra` | `log_vtn_pastagem_ha - log_vti_incra_2023_interp_ha` |
| `gap_fiscal_pastagem_fund` | `log_vtn_pastagem_ha - log_vprod_ha` |
| `gap_fiscal_media_incra` | `log_vtn_media_produtiva_ha - log_vti_incra_2023_interp_ha` |
| `gap_fiscal_media_fund` | `log_vtn_media_produtiva_ha - log_vprod_ha` |
| `log_pib_total_ctrl` | Logaritmo de `pib_total_ctrl` |
| `tem_fiscal` | Indicador binário: município com VTN fiscal disponível |

Os gaps são as variáveis de interesse central. Valores positivos indicam que o preço administrativo está acima do valor produtivo (ou que o fiscal está acima do INCRA, conforme o caso); valores negativos indicam o contrário.

---

## painel_publico_sidra.csv

Painel municipal consolidado dos blocos públicos (PAM e PIB) baixados via SIDRA/IBGE. Serve de insumo para `panel_incra.csv` e `cross_2023_fiscal.csv`.

| Campo | Descrição |
|---|---|
| Unidade de observação | município-ano |
| Chaves | `cod_mun`, `ano` |
| Período | 2017 a 2024 |
| Cobertura | 22.284 observações; 5.571 municípios |

| Variável | Significado |
|---|---|
| `cod_mun` | Código IBGE do município |
| `ano` | Ano observado |
| `vbp_agro` | Valor bruto da produção agrícola (R$ correntes) — PAM/IBGE, tabela 1612 |
| `area_agro` | Área plantada/colhida agrícola (hectares) — PAM/IBGE |
| `pib_total_ctrl` | PIB municipal total — IBGE Contas Regionais; valores interpolados nos anos sem observação direta quando `USE_INTERPOLATED_PIB_CONTROLS=TRUE` |
| `vab_agro_ctrl` | VAB agropecuário municipal — IBGE Contas Regionais; mesmo critério de interpolação |
| `share_agro_pib_ctrl` | `vab_agro_ctrl / pib_total_ctrl` |

A construção dos campos de PIB segue o mapeamento corrigido de tabelas (códigos 37 e 513) descrito no script e registrado no log de execução.
