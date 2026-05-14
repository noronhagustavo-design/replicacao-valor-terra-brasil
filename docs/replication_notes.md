# Notas de replicação

## Script principal

O único script necessário para reproduzir o pipeline completo é `code/script_terra_execucao_v9.R`. Ele organiza módulos numerados de 0 a 7:

- Módulo 0–1: configuração, instalação e carregamento de pacotes, funções auxiliares.
- Módulo 2: ETL do VTN INCRA a partir da planilha original.
- Módulo 3: ETL do VTN fiscal a partir da planilha original.
- Módulo 4: download SIDRA (PAM e PIB municipal), com chunking por UF.
- Módulo 5: construção do painel INCRA, do recorte transversal 2023 e do painel público SIDRA.
- Módulo 6: estimação dos blocos A e B, descritivas e tabelas formatadas.
- Módulo 7: análise espacial (Moran I e SAR), se os pacotes geobr/sf/spdep/spatialreg estiverem disponíveis.

Não há scripts subsidiários. Todas as funções auxiliares estão definidas dentro do próprio mestre.

## Outputs principais para o artigo

- `results/cobertura_geral.csv` — sumário de cobertura por base.
- `results/modelos_bloco_a_coeficientes.csv` e `results/modelos_bloco_a.html` — modelos do painel INCRA.
- `results/modelos_bloco_b_coeficientes.csv` e `results/modelos_bloco_b.html` — modelos do transversal 2023.
- `results/moran.csv` — diagnósticos de autocorrelação espacial.
- `results/modelo_sar.txt` — saída textual do SAR.
- `figures/scatter_vti_vs_vprod.png`, `figures/mapa_gap_incra_fund.png`, `figures/hist_gap_incra_fund.png`, `figures/correlacao_panel_incra.png`.

## Arquivos intermediários

Os demais arquivos em `data_processed/` são intermediários gerados pelo pipeline e ficam preservados no repositório por dois motivos: permitir auditoria das transformações e permitir reexecução parcial quando o SIDRA estiver fora do ar. Os principais intermediários são:

- `vti_incra_obs.csv` e `vti_incra_proxy_2023.csv`: separam a parte observada da parte interpolada do VTI INCRA.
- `vtn_fiscal_long.csv` e `vtn_fiscal_wide.csv`: ETL do fiscal nas duas formas usuais.
- `painel_pam.csv`, `painel_pib_raw.csv`, `painel_pib_ctrl.csv`: blocos componentes do painel público SIDRA.
- `panel_incra_winsor.csv` e `panel_incra_differences.csv`: derivações usadas como robustez nos modelos do Bloco A.
- `dicionario_municipios_incra.csv`: tabela de equivalência entre as planilhas INCRA e a malha IBGE.
- `base_espacial.gpkg`: malha municipal usada no bloco espacial, gravada localmente para evitar nova chamada ao `geobr` em reexecuções.

## Limitações que importam para replicação

1. **Cobertura desigual.** INCRA cobre 5.571 municípios; o VTN fiscal aparece em 2.640. O Bloco B é restrito ao subconjunto comum. Qualquer comparação com o universo INCRA precisa considerar esse recorte.
2. **Proxy 2023.** O VTI INCRA de 2023 não é observado. A proxy interpolada é construída a partir de 2022 e 2024, ponderada por proximidade temporal. O arquivo `vti_incra_proxy_2023.csv` carrega essa informação separadamente, e os modelos do Bloco B identificam a variável como `vti_incra_2023_interp_ha`.
3. **Controles macrofiscais interpolados.** PIB total e VAB agropecuário usam interpolação linear quando há lacuna nos anos não observados das Contas Regionais. O flag `USE_INTERPOLATED_PIB_CONTROLS=TRUE` no script ativa essa estratégia. Para refazer sem interpolação, basta inverter o flag — a cobertura dos modelos cai, porém.
4. **Bloco espacial opcional.** A execução do Moran I e do SAR depende de `geobr`, `sf`, `spdep` e `spatialreg`. Em ambientes sem esses pacotes, o pipeline registra a ausência no log e segue produzindo Blocos A e B normalmente.

## Dependências de rede e SIDRA

O módulo 4 baixa do SIDRA por UF, com retries automáticos e chunking variável conforme o tamanho da UF. Em execuções sucessivas, o script reaproveita os checkpoints intermediários em `projeto_terra_execucao_v9/dados_tratados/checkpoints/` quando existem.

Quem quiser pular o download SIDRA pode:

1. copiar `data_processed/painel_pam.csv`, `data_processed/painel_pib_raw.csv` e `data_processed/painel_pib_ctrl.csv` para `projeto_terra_execucao_v9/dados_tratados/` antes do `source()`;
2. ou simplesmente carregar os CSVs diretamente em R e ignorar o módulo 4.

## Versões usadas

As versões originais utilizadas estão listadas no log saneado em `logs/log_execucao.txt`. Para máxima compatibilidade, recomenda-se R 4.3.x ou superior e as versões mais recentes dos pacotes listados no README.
