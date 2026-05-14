################################################################################
# VALOR DA TERRA, CADASTRO RURAL E FUNÇÃO SOCIAL DA PROPRIEDADE NO BRASIL
# SCRIPT MESTRE — VERSÃO 9
#
# Foco desta versão:
#   - manter a estratégia de download SIDRA que já funcionou na v6;
#   - corrigir o mapeamento do PIB municipal (códigos 37 e 513);
#   - simplificar os modelos FE para evitar falhas por singleton/absorção;
#   - garantir a gravação de modelos_bloco_a.html, modelos_bloco_b.html,
#     cobertura_geral.csv e resumo_execucao.txt mesmo se o bloco espacial falhar;
#   - registrar explicitamente a escrita dos arquivos finais no log.
################################################################################

rm(list = ls())

options(
  scipen = 999,
  timeout = 600,
  encoding = "UTF-8",
  repos = c(CRAN = "https://cloud.r-project.org")
)

###############################################################################
# 0) CONFIGURAÇÃO
###############################################################################

PROJECT_DIR <- file.path(getwd(), "projeto_terra_execucao_v9")
DIRS <- c("dados_brutos", "dados_tratados", "dados_tratados/checkpoints", "resultados", "figuras", "tabelas", "logs")

for (d in DIRS) {
  dir.create(file.path(PROJECT_DIR, d), recursive = TRUE, showWarnings = FALSE)
}

ANOS_INCRA <- c(2017L, 2022L, 2024L)
ANO_FISCAL <- 2023L
ANOS_CENSO <- c(2006L, 2017L)
ANOS_PUBLICOS_ALVO <- sort(unique(c(ANOS_INCRA, ANO_FISCAL)))
ANOS_PIB_BRUTOS <- c(2017L, 2021L)

PATTERNS_INCRA_XLSX  <- c("^VTN[_ ]?INCRA\\.(xlsx|xls)$", "^incra.*\\.(xlsx|xls)$")
PATTERNS_FISCAL_XLSX <- c("^VTN[_ ]?Fiscal\\.(xlsx|xls)$", "^fiscal.*\\.(xlsx|xls)$")

STRICT_DUPLICATES <- TRUE
USE_INTERPOLATED_PIB_CONTROLS <- TRUE

PKGS_REQUIRED <- c(
  "sidrar",
  "dplyr", "tidyr", "stringr", "purrr", "data.table", "janitor", "rlang",
  "readr", "readxl", "writexl",
  "ggplot2", "corrplot",
  "fixest", "broom", "modelsummary",
  "knitr", "kableExtra"
)

PKGS_OPTIONAL <- c("geobr", "sf", "spdep", "spatialreg", "stringdist")

install_and_load <- function(pkgs, required = TRUE) {
  for (pkg in pkgs) {
    if (!requireNamespace(pkg, quietly = TRUE)) {
      tryCatch(
        install.packages(pkg, dependencies = TRUE),
        error = function(e) {
          msg <- sprintf("Falha ao instalar pacote '%s': %s", pkg, e$message)
          if (required) stop(msg) else message(msg)
        }
      )
    }
    ok <- suppressPackageStartupMessages(require(pkg, character.only = TRUE))
    if (!ok && required) stop(sprintf("Pacote obrigatório '%s' não pôde ser carregado.", pkg))
  }
}

install_and_load(PKGS_REQUIRED, TRUE)
install_and_load(PKGS_OPTIONAL, FALSE)

GEOBR_OK <- requireNamespace("geobr", quietly = TRUE)
SF_OK <- requireNamespace("sf", quietly = TRUE)
SPDEP_OK <- requireNamespace("spdep", quietly = TRUE)
SAR_OK <- requireNamespace("spatialreg", quietly = TRUE)
STRINGDIST_OK <- requireNamespace("stringdist", quietly = TRUE)
SPATIAL_OK <- GEOBR_OK && SF_OK && SPDEP_OK

LOG_FILE <- file.path(PROJECT_DIR, "logs", paste0("log_execucao_", format(Sys.time(), "%Y%m%d_%H%M%S"), ".txt"))
LOG_CON <- file(LOG_FILE, open = "wt")
on.exit(close(LOG_CON), add = TRUE)

log_msg <- function(...) {
  msg <- paste0("[", format(Sys.time(), "%Y-%m-%d %H:%M:%S"), "] ", paste0(..., collapse = ""))
  writeLines(msg, LOG_CON)
  flush(LOG_CON)
  cat(msg, "\n")
}

log_msg("Início da execução.")
log_msg("PROJECT_DIR = ", PROJECT_DIR)
log_msg("ANOS_INCRA = ", paste(ANOS_INCRA, collapse = ", "))
log_msg("ANO_FISCAL = ", ANO_FISCAL)
log_msg("ANOS_PUBLICOS_ALVO = ", paste(ANOS_PUBLICOS_ALVO, collapse = ", "))
log_msg("USE_INTERPOLATED_PIB_CONTROLS = ", USE_INTERPOLATED_PIB_CONTROLS)
log_msg("GEOBR_OK = ", GEOBR_OK, " | SF_OK = ", SF_OK, " | SPDEP_OK = ", SPDEP_OK, " | SAR_OK = ", SAR_OK)

UFS_BR <- c("11","12","13","14","15","16","17","21","22","23","24","25","26","27","28","29","31","32","33","35","41","42","43","50","51","52","53")
UFS_SIGLA <- c("RO","AC","AM","RR","PA","AP","TO","MA","PI","CE","RN","PB","PE","AL","SE","BA","MG","ES","RJ","SP","PR","SC","RS","MS","MT","GO","DF")
UF_MAP <- stats::setNames(UFS_SIGLA, UFS_BR)

###############################################################################
# 1) FUNÇÕES AUXILIARES
###############################################################################

save_csv_xlsx <- function(df, stem) {
  if (is.null(df)) return(invisible(NULL))
  d <- as.data.frame(df)
  readr::write_csv(d, paste0(stem, ".csv"))
  writexl::write_xlsx(d, paste0(stem, ".xlsx"))
}

save_text <- function(lines, path) {
  writeLines(as.character(lines), con = path, useBytes = TRUE)
}

find_col <- function(nms, patterns) {
  for (p in patterns) {
    idx <- which(stringr::str_detect(nms, stringr::regex(p, ignore_case = TRUE)))
    if (length(idx) > 0) return(nms[idx[1]])
  }
  NA_character_
}

find_existing_file <- function(patterns, search_dirs = c(file.path(PROJECT_DIR, "dados_brutos"), getwd())) {
  hits_all <- character(0)
  for (d in search_dirs) {
    if (!dir.exists(d)) next
    files <- list.files(d, full.names = TRUE, ignore.case = TRUE)
    for (p in patterns) {
      hits <- files[stringr::str_detect(basename(files), stringr::regex(p, ignore_case = TRUE))]
      hits_all <- c(hits_all, hits)
    }
  }
  hits_all <- unique(hits_all)
  if (length(hits_all) == 0) return(NA_character_)
  hits_all[1]
}

read_tabular_flexible <- function(path, col_names = TRUE) {
  ext <- tolower(tools::file_ext(path))
  if (ext %in% c("xlsx", "xls")) stop("Use leitor específico para Excel.")
  first_line <- readLines(path, n = 1, warn = FALSE)
  n_comma <- stringr::str_count(first_line, ",")
  n_semicolon <- stringr::str_count(first_line, ";")
  delim <- ifelse(n_semicolon > n_comma, ";", ",")
  readr::read_delim(
    path,
    delim = delim,
    col_names = col_names,
    show_col_types = FALSE,
    locale = readr::locale(encoding = "UTF-8")
  )
}

read_sheet_or_csv_export <- function(workbook_path, sheet_name, csv_patterns) {
  if (!is.na(workbook_path) && file.exists(workbook_path)) {
    return(readxl::read_excel(workbook_path, sheet = sheet_name))
  }
  csv_path <- find_existing_file(csv_patterns)
  if (!is.na(csv_path) && file.exists(csv_path)) {
    return(read_tabular_flexible(csv_path, col_names = TRUE))
  }
  stop("Não foi possível localizar nem workbook nem CSV exportado para a sheet '", sheet_name, "'.")
}

to_num <- function(x) {
  if (is.numeric(x)) return(as.numeric(x))
  x <- trimws(as.character(x))
  x <- ifelse(
    stringr::str_detect(x, ","),
    stringr::str_replace_all(stringr::str_replace_all(x, "\\.", ""), ",", "."),
    x
  )
  suppressWarnings(as.numeric(x))
}

parse_brl <- function(x) {
  if (is.numeric(x)) return(as.numeric(x))
  x <- trimws(as.character(x))
  if (is.na(x) || x == "" || stringr::str_detect(stringr::str_to_lower(x), "s/informa")) return(NA_real_)
  x <- stringr::str_replace_all(x, "R\\$\\s*", "")
  x <- stringr::str_replace_all(x, "\\.", "")
  x <- stringr::str_replace_all(x, ",", ".")
  suppressWarnings(as.numeric(x))
}

winsorize_vec <- function(x, probs = c(0.01, 0.99)) {
  if (!is.numeric(x) || sum(!is.na(x)) < 5) return(x)
  q <- stats::quantile(x, probs = probs, na.rm = TRUE, names = FALSE)
  pmin(pmax(x, q[1]), q[2])
}

normalize_name_strict <- function(x) {
  x <- as.character(x)
  x <- iconv(x, from = "", to = "ASCII//TRANSLIT")
  x <- toupper(x)
  x <- stringr::str_squish(x)
  x
}

normalize_name_loose <- function(x) {
  x <- normalize_name_strict(x)
  x <- stringr::str_replace_all(x, "[^A-Z0-9 ]", " ")
  x <- stringr::str_squish(x)
  x
}

normalize_class_label <- function(x) {
  x <- stringr::str_squish(stringr::str_replace_all(as.character(x), "\n", " "))
  if (stringr::str_detect(x, stringr::regex("Lavoura.*Boa", ignore_case = TRUE))) return("lavoura_aptidao_boa")
  if (stringr::str_detect(x, stringr::regex("Lavoura.*Regular", ignore_case = TRUE))) return("lavoura_aptidao_regular")
  if (stringr::str_detect(x, stringr::regex("Lavoura.*Restrita", ignore_case = TRUE))) return("lavoura_aptidao_restrita")
  if (stringr::str_detect(x, stringr::regex("Pastagem.*Plantada", ignore_case = TRUE))) return("pastagem_plantada")
  if (stringr::str_detect(x, stringr::regex("Silvicultura|Pastagem Natural", ignore_case = TRUE))) return("silvicultura_ou_pastagem_natural")
  if (stringr::str_detect(x, stringr::regex("Preserva", ignore_case = TRUE))) return("preservacao_fauna_e_flora")
  janitor::make_clean_names(x)
}

add_territory_info <- function(df) {
  df %>%
    dplyr::mutate(
      cod_mun = as.integer(cod_mun),
      uf_num = substr(sprintf("%07d", cod_mun), 1, 2),
      regiao = dplyr::case_when(
        uf_num %in% c("11", "12", "13", "14", "15", "16", "17") ~ "Norte",
        uf_num %in% c("21", "22", "23", "24", "25", "26", "27", "28", "29") ~ "Nordeste",
        uf_num %in% c("31", "32", "33", "35") ~ "Sudeste",
        uf_num %in% c("41", "42", "43") ~ "Sul",
        uf_num %in% c("50", "51", "52", "53") ~ "Centro-Oeste",
        TRUE ~ NA_character_
      )
    )
}

coverage_of <- function(df, name) {
  if (is.null(df) || nrow(df) == 0) {
    return(tibble::tibble(base = name, n_obs = 0L, n_municipios = 0L, ano_min = NA_integer_, ano_max = NA_integer_))
  }
  tibble::tibble(
    base = name,
    n_obs = nrow(df),
    n_municipios = if ("cod_mun" %in% names(df)) dplyr::n_distinct(df$cod_mun) else NA_integer_,
    ano_min = if ("ano" %in% names(df)) suppressWarnings(min(df$ano, na.rm = TRUE)) else NA_integer_,
    ano_max = if ("ano" %in% names(df)) suppressWarnings(max(df$ano, na.rm = TRUE)) else NA_integer_
  )
}

desc_stats <- function(df, vars) {
  out <- lapply(vars, function(v) {
    if (!v %in% names(df)) return(NULL)
    x <- df[[v]]
    if (!is.numeric(x) || all(is.na(x))) return(NULL)
    tibble::tibble(
      variavel = v,
      n = sum(!is.na(x)),
      media = mean(x, na.rm = TRUE),
      dp = stats::sd(x, na.rm = TRUE),
      min = min(x, na.rm = TRUE),
      p01 = stats::quantile(x, 0.01, na.rm = TRUE, names = FALSE),
      p25 = stats::quantile(x, 0.25, na.rm = TRUE, names = FALSE),
      mediana = stats::median(x, na.rm = TRUE),
      p75 = stats::quantile(x, 0.75, na.rm = TRUE, names = FALSE),
      p99 = stats::quantile(x, 0.99, na.rm = TRUE, names = FALSE),
      max = max(x, na.rm = TRUE)
    )
  })
  dplyr::bind_rows(out)
}

check_duplicates <- function(df, keys, label, strict = TRUE) {
  dup <- df %>%
    dplyr::count(dplyr::across(dplyr::all_of(keys)), name = "n") %>%
    dplyr::filter(n > 1)
  if (nrow(dup) > 0) {
    save_csv_xlsx(dup, file.path(PROJECT_DIR, "resultados", paste0("duplicatas_", label)))
    msg <- sprintf("A base '%s' contém duplicatas em [%s].", label, paste(keys, collapse = ", "))
    if (strict) stop(msg) else log_msg("ALERTA: ", msg, " Mantendo apenas a primeira ocorrência.")
  }
  if (nrow(dup) > 0 && !strict) {
    df <- df %>% dplyr::distinct(!!!rlang::syms(keys), .keep_all = TRUE)
  }
  df
}

safe_feols <- function(formula, data, model_name, vcov_arg = NULL) {
  tryCatch(
    {
      if (is.null(vcov_arg)) {
        fixest::feols(formula, data = data, cluster = ~cod_mun)
      } else {
        fixest::feols(formula, data = data, vcov = vcov_arg)
      }
    },
    error = function(e) {
      log_msg("Falha em ", model_name, ": ", e$message)
      NULL
    }
  )
}


write_model_outputs <- function(models, stem, title_text = NULL) {
  html_path <- paste0(stem, ".html")
  tex_path  <- paste0(stem, ".tex")
  csv_path  <- paste0(stem, "_coeficientes.csv")

  if (length(models) == 0) {
    empty_df <- tibble::tibble(modelo = character(), term = character(), estimate = numeric(),
                               std.error = numeric(), statistic = numeric(), p.value = numeric())
    save_csv_xlsx(empty_df, sub("_coeficientes$", "", csv_path))
    html_lines <- c(
      "<html><head><meta charset='utf-8'></head><body>",
      if (!is.null(title_text)) paste0("<h2>", title_text, "</h2>") else "",
      "<p>Nenhum modelo pôde ser estimado com a amostra disponível nesta execução.</p>",
      "</body></html>"
    )
    writeLines(html_lines, html_path, useBytes = TRUE)
    writeLines(c("% Nenhum modelo estimado nesta execução."), tex_path, useBytes = TRUE)
    log_msg("Arquivo final escrito: ", gsub(paste0(PROJECT_DIR, "/?"), "", html_path))
    log_msg("Arquivo final escrito: ", gsub(paste0(PROJECT_DIR, "/?"), "", csv_path))
    return(invisible(NULL))
  }

  coef_df <- purrr::imap_dfr(models, function(mod, nm) {
    out <- tryCatch(broom::tidy(mod, conf.int = TRUE), error = function(e) NULL)
    if (is.null(out)) return(NULL)
    out %>% dplyr::mutate(modelo = nm, .before = 1)
  })

  if (!is.null(coef_df) && nrow(coef_df) > 0) {
    readr::write_csv(coef_df, csv_path)
    log_msg("Arquivo final escrito: ", gsub(paste0(PROJECT_DIR, "/?"), "", csv_path))
  } else {
    coef_df <- tibble::tibble(modelo = character(), term = character(), estimate = numeric(),
                              std.error = numeric(), statistic = numeric(), p.value = numeric())
    readr::write_csv(coef_df, csv_path)
    log_msg("Arquivo final escrito: ", gsub(paste0(PROJECT_DIR, "/?"), "", csv_path))
  }

  ok_html <- FALSE
  ok_tex <- FALSE

  tryCatch({
    modelsummary::modelsummary(
      models,
      output = html_path,
      stars = TRUE,
      title = title_text
    )
    ok_html <- TRUE
  }, error = function(e) {
    log_msg("Falha ao escrever HTML de modelos em ", stem, ": ", e$message)
  })

  tryCatch({
    modelsummary::modelsummary(
      models,
      output = tex_path,
      stars = TRUE,
      title = title_text
    )
    ok_tex <- TRUE
  }, error = function(e) {
    log_msg("Falha ao escrever TEX de modelos em ", stem, ": ", e$message)
  })

  if (!ok_html) {
    html_table <- tryCatch({
      knitr::kable(coef_df, format = "html", digits = 4, caption = title_text) |>
        kableExtra::kable_styling(full_width = FALSE)
    }, error = function(e) NULL)
    if (!is.null(html_table)) {
      writeLines(as.character(html_table), html_path, useBytes = TRUE)
      ok_html <- TRUE
    } else {
      writeLines(c("<html><body><p>Falha na geração da tabela HTML.</p></body></html>"), html_path, useBytes = TRUE)
    }
  }

  if (!ok_tex) {
    tex_lines <- c(
      "\\begin{table}[!htbp]\\centering",
      if (!is.null(title_text)) paste0("\\caption{", gsub("_", "\\\\_", title_text), "}") else "",
      "\\begin{tabular}{llrrrr}",
      "\\hline",
      "modelo & term & estimate & std.error & statistic & p.value \\\\",
      "\\hline"
    )
    if (nrow(coef_df) > 0) {
      rows <- apply(coef_df[, intersect(c("modelo","term","estimate","std.error","statistic","p.value"), names(coef_df))], 1, function(r) {
        vals <- gsub("_", "\\\\_", as.character(r))
        paste(vals, collapse = " & ")
      })
      tex_lines <- c(tex_lines, paste0(rows, " \\\\"))
    }
    tex_lines <- c(tex_lines, "\\hline", "\\end{tabular}", "\\end{table}")
    writeLines(tex_lines, tex_path, useBytes = TRUE)
  }

  log_msg("Arquivo final escrito: ", gsub(paste0(PROJECT_DIR, "/?"), "", html_path))
  log_msg("Arquivo final escrito: ", gsub(paste0(PROJECT_DIR, "/?"), "", tex_path))
  invisible(coef_df)
}

write_model_bundle <- function(models, stem, title = NULL) {
  models <- purrr::compact(models)
  coef_df <- purrr::imap_dfr(models, function(mod, nm) {
    tryCatch(
      broom::tidy(mod, conf.int = TRUE) %>% dplyr::mutate(modelo = nm, .before = 1),
      error = function(e) tibble::tibble(modelo = nm, term = paste("ERRO:", e$message), estimate = NA_real_)
    )
  })

  save_csv_xlsx(coef_df, paste0(stem, "_coeficientes"))
  log_msg("  Coeficientes salvos em ", paste0(stem, "_coeficientes.csv"))

  html_path <- paste0(stem, ".html")
  tex_path <- paste0(stem, ".tex")

  html_ok <- FALSE
  tryCatch({
    modelsummary::modelsummary(
      models,
      output = html_path,
      stars = TRUE,
      title = title,
      gof_omit = "AIC|BIC|Log.Lik|Adj"
    )
    html_ok <- file.exists(html_path)
  }, error = function(e) {
    log_msg("  modelsummary HTML falhou em ", basename(stem), ": ", e$message)
  })

  if (!html_ok) {
    html_fallback <- as.character(
      knitr::kable(coef_df, format = "html", digits = 4, caption = title) %>%
        kableExtra::kable_styling(bootstrap_options = c("striped", "hover"), full_width = FALSE)
    )
    writeLines(html_fallback, html_path)
  }
  log_msg("  HTML salvo em ", html_path)

  tryCatch({
    modelsummary::modelsummary(
      models,
      output = tex_path,
      stars = TRUE,
      title = title,
      gof_omit = "AIC|BIC|Log.Lik|Adj"
    )
  }, error = function(e) {
    log_msg("  modelsummary TEX falhou em ", basename(stem), ": ", e$message)
    tex_fallback <- as.character(knitr::kable(coef_df, format = "latex", digits = 4, booktabs = TRUE, caption = title))
    writeLines(tex_fallback, tex_path)
  })
  log_msg("  TEX salvo em ", tex_path)

  invisible(coef_df)
}

sidrar_get_retry <- function(..., tries = 3, sleep_base = 1) {
  last_err <- NULL
  for (i in seq_len(tries)) {
    res <- tryCatch(sidrar::get_sidra(...), error = function(e) e)
    if (!inherits(res, "error")) return(res)
    last_err <- res
    Sys.sleep(sleep_base * i)
  }
  stop(last_err$message)
}

parse_sidra_value <- function(x) {
  x <- trimws(as.character(x))
  x[x == "-"] <- "0"
  x[stringr::str_detect(x, "^(X|\\.\\.|\\.\\.\\.|[A-WYZ])$")] <- NA_character_
  x <- ifelse(
    stringr::str_detect(x, ","),
    stringr::str_replace_all(stringr::str_replace_all(x, "\\.", ""), ",", "."),
    x
  )
  suppressWarnings(as.numeric(x))
}

extract_sidrar_common <- function(df) {
  df <- janitor::clean_names(df)
  nms <- names(df)

  mun_col <- find_col(nms, c("^municipio_codigo$", "^localidade_codigo$", "^cidade_codigo$", "^n6c$", "^d6c$", "^municipio$"))
  ano_col <- find_col(nms, c("^ano_codigo$", "^periodo_codigo$", "^ano$", "^d3c$", "^d2c$", "^mes_codigo$"))
  var_col <- find_col(nms, c("^variavel_codigo$", "^variavel_.*codigo$", "^d1c$", "^variavel$"))
  val_col <- find_col(nms, c("^valor$", "^value$", "^v$"))

  if (any(is.na(c(mun_col, ano_col, var_col, val_col)))) {
    stop("Colunas esperadas não encontradas no retorno do SIDRAR.")
  }

  out <- df %>%
    dplyr::transmute(
      cod_mun = as.integer(to_num(.data[[mun_col]])),
      ano = as.integer(stringr::str_extract(as.character(.data[[ano_col]]), "\\d{4}")),
      variavel_codigo = as.character(.data[[var_col]]),
      valor = parse_sidra_value(.data[[val_col]])
    ) %>%
    dplyr::filter(!is.na(cod_mun), !is.na(ano), !is.na(variavel_codigo))

  out
}

extract_sidrar_pam_allproducts <- function(df) {
  df <- janitor::clean_names(df)
  nms <- names(df)

  mun_col <- find_col(nms, c("^municipio_codigo$", "^localidade_codigo$", "^cidade_codigo$", "^n6c$", "^d6c$", "^municipio$"))
  ano_col <- find_col(nms, c("^ano_codigo$", "^periodo_codigo$", "^ano$", "^d3c$", "^d2c$"))
  var_col <- find_col(nms, c("^variavel_codigo$", "^variavel_.*codigo$", "^d1c$", "^variavel$"))
  val_col <- find_col(nms, c("^valor$", "^value$", "^v$"))
  prod_code_col <- find_col(nms, c("produto.*codigo$", "lavouras.*codigo$", "^c782c$", "^d4c$", "^d5c$"))
  prod_name_col <- find_col(nms, c("produto", "lavouras", "^c782n$", "^d4n$", "^d5n$"))

  if (any(is.na(c(mun_col, ano_col, var_col, val_col)))) {
    stop("Colunas esperadas não encontradas no retorno da PAM/SIDRAR.")
  }

  out <- df %>%
    dplyr::transmute(
      cod_mun = as.integer(to_num(.data[[mun_col]])),
      ano = as.integer(stringr::str_extract(as.character(.data[[ano_col]]), "\\d{4}")),
      variavel_codigo = as.character(.data[[var_col]]),
      valor = parse_sidra_value(.data[[val_col]]),
      produto_codigo = if (!is.na(prod_code_col)) as.character(.data[[prod_code_col]]) else NA_character_,
      produto_nome = if (!is.na(prod_name_col)) as.character(.data[[prod_name_col]]) else NA_character_
    ) %>%
    dplyr::filter(!is.na(cod_mun), !is.na(ano), !is.na(variavel_codigo)) %>%
    dplyr::mutate(produto_nome_norm = normalize_name_strict(produto_nome)) %>%
    dplyr::filter(is.na(produto_nome_norm) | produto_nome_norm != "TOTAL") %>%
    dplyr::filter(is.na(produto_codigo) | !produto_codigo %in% c("0", "000", "all")) %>%
    dplyr::select(cod_mun, ano, variavel_codigo, valor)

  out
}

ensure_cols <- function(df, cols) {
  for (cl in cols) if (!cl %in% names(df)) df[[cl]] <- NA_real_
  df
}

split_vector <- function(x, chunk_size) {
  split(x, ceiling(seq_along(x) / chunk_size))
}

interpolate_ctrl <- function(df_raw, value_cols, years_target) {
  if (is.null(df_raw) || nrow(df_raw) == 0) return(NULL)
  out_list <- lapply(value_cols, function(vcol) {
    grid <- tidyr::expand_grid(cod_mun = sort(unique(df_raw$cod_mun)), ano = years_target)
    tmp <- grid %>%
      dplyr::left_join(df_raw %>% dplyr::select(cod_mun, ano, value = !!rlang::sym(vcol)), by = c("cod_mun", "ano")) %>%
      dplyr::group_by(cod_mun) %>%
      dplyr::group_modify(~{
        x <- .x$ano
        y <- .x$value
        if (sum(!is.na(y)) >= 2) {
          .x$value <- approx(x = x[!is.na(y)], y = y[!is.na(y)], xout = x, rule = 2)$y
        } else if (sum(!is.na(y)) == 1) {
          .x$value <- rep(y[!is.na(y)][1], length(y))
        } else {
          .x$value <- rep(NA_real_, length(y))
        }
        .x
      }) %>%
      dplyr::ungroup() %>%
      dplyr::rename(!!vcol := value)
    tmp
  })

  out <- purrr::reduce(out_list, dplyr::full_join, by = c("cod_mun", "ano"))
  out
}

###############################################################################
# 2) ETL VTI INCRA
###############################################################################

etl_vti_incra <- function() {
  log_msg("MÓDULO 2 — ETL VTI INCRA.")

  workbook_path <- find_existing_file(PATTERNS_INCRA_XLSX)
  if (is.na(workbook_path)) {
    log_msg("  Workbook do INCRA não encontrado; tentando CSVs exportados.")
  } else {
    log_msg("  Workbook INCRA: ", workbook_path)
  }

  ft_valor <- read_sheet_or_csv_export(
    workbook_path = workbook_path,
    sheet_name = "ft_valor",
    csv_patterns = c("ft_valor\\.csv$", "VTN[_ ]INCRA.*ft_valor\\.csv$")
  ) %>% janitor::clean_names()

  dlocalizacao <- read_sheet_or_csv_export(
    workbook_path = workbook_path,
    sheet_name = "dlocalizacao",
    csv_patterns = c("dlocalizacao\\.csv$", "VTN[_ ]INCRA.*dlocalizacao\\.csv$")
  ) %>% janitor::clean_names()

  vti_incra_obs <- ft_valor %>%
    dplyr::transmute(
      cod_mun = as.integer(cd_mun),
      ano = as.integer(ano_ref),
      vti_incra_ha = as.numeric(vti_med)
    ) %>%
    dplyr::filter(!is.na(cod_mun), !is.na(ano), !is.na(vti_incra_ha), ano %in% ANOS_INCRA)

  municipio_dict_incra <- dlocalizacao %>%
    dplyr::transmute(
      cod_mun = as.integer(cd_mun),
      nome_municipio = as.character(nm_mun),
      uf_sigla = as.character(uf)
    ) %>%
    dplyr::filter(!is.na(cod_mun)) %>%
    dplyr::distinct(cod_mun, .keep_all = TRUE) %>%
    dplyr::mutate(
      nome_norm_strict = normalize_name_strict(nome_municipio),
      nome_norm_loose = normalize_name_loose(nome_municipio)
    )

  vti_incra_obs <- vti_incra_obs %>%
    dplyr::left_join(municipio_dict_incra %>% dplyr::select(cod_mun, nome_municipio, uf_sigla), by = "cod_mun") %>%
    dplyr::distinct(cod_mun, ano, .keep_all = TRUE) %>%
    add_territory_info()

  vti_incra_obs <- check_duplicates(vti_incra_obs, c("cod_mun", "ano"), "vti_incra_obs", strict = STRICT_DUPLICATES)

  vti_incra_proxy_2023 <- vti_incra_obs %>%
    dplyr::filter(ano %in% c(2022L, 2024L), !is.na(vti_incra_ha), vti_incra_ha > 0) %>%
    dplyr::group_by(cod_mun, nome_municipio, uf_sigla, regiao) %>%
    dplyr::summarise(
      tem_2022 = any(ano == 2022L),
      tem_2024 = any(ano == 2024L),
      vti_2022 = dplyr::if_else(any(ano == 2022L), vti_incra_ha[ano == 2022L][1], NA_real_),
      vti_2024 = dplyr::if_else(any(ano == 2024L), vti_incra_ha[ano == 2024L][1], NA_real_),
      .groups = "drop"
    ) %>%
    dplyr::mutate(
      ano = ANO_FISCAL,
      vti_incra_2023_interp_ha = dplyr::if_else(
        tem_2022 & tem_2024 & vti_2022 > 0 & vti_2024 > 0,
        exp((log(vti_2022) + log(vti_2024)) / 2),
        NA_real_
      )
    ) %>%
    dplyr::select(cod_mun, nome_municipio, uf_sigla, regiao, ano, vti_incra_2023_interp_ha)

  save_csv_xlsx(vti_incra_obs, file.path(PROJECT_DIR, "dados_tratados", "vti_incra_obs"))
  save_csv_xlsx(vti_incra_proxy_2023, file.path(PROJECT_DIR, "dados_tratados", "vti_incra_proxy_2023"))
  save_csv_xlsx(municipio_dict_incra, file.path(PROJECT_DIR, "dados_tratados", "dicionario_municipios_incra"))

  list(
    vti_incra_obs = vti_incra_obs,
    vti_incra_proxy_2023 = vti_incra_proxy_2023,
    municipio_dict_incra = municipio_dict_incra
  )
}

###############################################################################
# 3) ETL VTN FISCAL
###############################################################################

read_fiscal_inputs <- function() {
  workbook_path <- find_existing_file(PATTERNS_FISCAL_XLSX)
  csv_paths <- list.files(file.path(PROJECT_DIR, "dados_brutos"), pattern = "Table.*\\.csv$", full.names = TRUE, ignore.case = TRUE)

  if (!is.na(workbook_path) && file.exists(workbook_path)) {
    sheets <- readxl::excel_sheets(workbook_path)
    items <- lapply(seq_along(sheets), function(i) {
      list(
        source_type = "xlsx",
        name = sheets[i],
        order = i,
        data = readxl::read_excel(workbook_path, sheet = sheets[i], col_names = FALSE, col_types = "text")
      )
    })
    return(items)
  }

  if (length(csv_paths) > 0) {
    ord_num <- suppressWarnings(as.integer(stringr::str_extract(basename(csv_paths), "\\d+")))
    ord_num[is.na(ord_num)] <- seq_along(csv_paths)
    csv_paths <- csv_paths[order(ord_num)]
    items <- lapply(seq_along(csv_paths), function(i) {
      list(
        source_type = "csv",
        name = basename(csv_paths[i]),
        order = i,
        data = read_tabular_flexible(csv_paths[i], col_names = FALSE)
      )
    })
    return(items)
  }

  stop("Não foi encontrado nem o workbook fiscal nem tabelas CSV exportadas.")
}

is_state_header <- function(text) {
  if (is.na(text) || trimws(text) == "") return(FALSE)
  stringr::str_detect(trimws(text), stringr::regex("^[A-ZÁÀÂÃÉÈÊÍÌÎÓÒÔÕÚÙÛÇ' ]+\\s*-\\s*[A-Z]{2}$", ignore_case = FALSE))
}

extract_state_uf <- function(text) {
  if (!is_state_header(text)) return(NA_character_)
  uf <- trimws(stringr::str_extract(text, "[A-Z]{2}$"))
  if (!uf %in% UF_MAP) return(NA_character_)
  uf
}

is_class_header_row <- function(values) {
  values <- values[!is.na(values) & trimws(values) != ""]
  if (length(values) == 0) return(FALSE)
  stringr::str_detect(trimws(values[1]), stringr::regex("^Nome\\s+Munic", ignore_case = TRUE))
}

extract_classes_from_row <- function(values) {
  values <- as.character(values)
  values <- values[!is.na(values) & trimws(values) != ""]
  if (length(values) <= 1) return(character(0))
  raw_classes <- values[-1]
  normalized <- vapply(raw_classes, normalize_class_label, FUN.VALUE = character(1))
  normalized[normalized != ""]
}

is_title_row <- function(text) {
  if (is.na(text) || trimws(text) == "") return(FALSE)
  stringr::str_detect(text, stringr::regex("VALORES DE TERRA NUA|EXERCICIO|EXERCÍCIO", ignore_case = TRUE))
}

looks_like_value <- function(x) {
  if (is.na(x) || trimws(x) == "") return(FALSE)
  stringr::str_detect(trimws(x), stringr::regex("^R\\$|s/informa", ignore_case = TRUE))
}

etl_vtn_fiscal <- function(municipio_dict_incra) {
  log_msg("MÓDULO 3 — ETL VTN Fiscal.")

  items <- read_fiscal_inputs()

  default_classes <- c(
    "lavoura_aptidao_boa",
    "lavoura_aptidao_regular",
    "lavoura_aptidao_restrita",
    "pastagem_plantada",
    "silvicultura_ou_pastagem_natural",
    "preservacao_fauna_e_flora"
  )

  current_uf <- NA_character_
  current_classes <- default_classes
  rows_out <- list()
  idx_out <- 0L

  for (item in items) {
    log_msg("  Processando fonte fiscal: ", item$name)
    df_raw <- item$data
    df_raw <- dplyr::mutate(df_raw, dplyr::across(dplyr::everything(), ~ifelse(is.na(.x), NA_character_, trimws(as.character(.x)))))

    for (i in seq_len(nrow(df_raw))) {
      row_values <- as.character(unlist(df_raw[i, ], use.names = FALSE))
      nonempty <- row_values[!is.na(row_values) & trimws(row_values) != ""]
      if (length(nonempty) == 0) next

      first_val <- trimws(nonempty[1])
      if (is_title_row(first_val)) next

      if (is_state_header(first_val)) {
        current_uf <- extract_state_uf(first_val)
        next
      }

      if (is_class_header_row(nonempty)) {
        classes_found <- extract_classes_from_row(nonempty)
        if (length(classes_found) > 0) current_classes <- classes_found
        next
      }

      if (is.na(current_uf) || current_uf == "") next

      municipio_nome <- first_val
      tail_values <- nonempty[-1]
      value_tokens <- tail_values[vapply(tail_values, looks_like_value, logical(1))]

      if (length(value_tokens) == 0) next
      n_map <- min(length(value_tokens), length(current_classes))
      if (n_map == 0) next

      for (j in seq_len(n_map)) {
        idx_out <- idx_out + 1L
        rows_out[[idx_out]] <- tibble::tibble(
          source_name = item$name,
          source_order = item$order,
          row_number = i,
          uf_sigla = current_uf,
          municipio_nome_original = municipio_nome,
          municipio_nome_norm_strict = normalize_name_strict(municipio_nome),
          municipio_nome_norm_loose = normalize_name_loose(municipio_nome),
          ano = ANO_FISCAL,
          classe_aptidao = current_classes[j],
          vtn_fiscal_ha = parse_brl(value_tokens[j])
        )
      }
    }
  }

  fiscal_long_raw <- dplyr::bind_rows(rows_out) %>% dplyr::filter(!is.na(vtn_fiscal_ha))
  save_csv_xlsx(fiscal_long_raw, file.path(PROJECT_DIR, "dados_tratados", "vtn_fiscal_long_raw"))

  dict_combined <- municipio_dict_incra %>%
    dplyr::transmute(
      cod_mun,
      nome_municipio,
      uf_sigla,
      nome_norm_strict,
      nome_norm_loose,
      source_dict = "incra"
    )

  if (GEOBR_OK && SF_OK) {
    tryCatch({
      geobr_dict <- geobr::read_municipality(code_muni = "all", year = 2020, simplified = TRUE, showProgress = FALSE) %>%
        sf::st_drop_geometry() %>%
        janitor::clean_names()
      geobr_code_col <- find_col(names(geobr_dict), c("^code_muni$", "^cod_mun$"))
      geobr_name_col <- find_col(names(geobr_dict), c("^name_muni$", "^name_municipality$", "^nome_municipio$"))
      geobr_uf_col <- find_col(names(geobr_dict), c("^abbrev_state$", "^uf$"))

      geobr_dict <- geobr_dict %>%
        dplyr::transmute(
          cod_mun = as.integer(.data[[geobr_code_col]]),
          nome_municipio = as.character(.data[[geobr_name_col]]),
          uf_sigla = as.character(.data[[geobr_uf_col]])
        ) %>%
        dplyr::mutate(
          nome_norm_strict = normalize_name_strict(nome_municipio),
          nome_norm_loose = normalize_name_loose(nome_municipio),
          source_dict = "geobr"
        )

      dict_combined <<- dplyr::bind_rows(dict_combined, geobr_dict) %>% dplyr::distinct(cod_mun, .keep_all = TRUE)
    }, error = function(e) {
      log_msg("  geobr indisponível para matching complementar: ", e$message)
    })
  }

  dict_unique_strict <- dict_combined %>%
    dplyr::count(uf_sigla, nome_norm_strict, name = "n_dict") %>%
    dplyr::filter(n_dict == 1L) %>%
    dplyr::select(uf_sigla, nome_norm_strict)

  dict_ambiguous_strict <- dict_combined %>%
    dplyr::count(uf_sigla, nome_norm_strict, name = "n_dict") %>%
    dplyr::filter(n_dict > 1L)

  fiscal_auto <- fiscal_long_raw %>%
    dplyr::left_join(dict_unique_strict, by = c("uf_sigla", "municipio_nome_norm_strict" = "nome_norm_strict")) %>%
    dplyr::left_join(
      dict_combined %>% dplyr::semi_join(dict_unique_strict, by = c("uf_sigla", "nome_norm_strict")),
      by = c("uf_sigla", "municipio_nome_norm_strict" = "nome_norm_strict")
    ) %>%
    dplyr::mutate(match_status = dplyr::if_else(!is.na(cod_mun), "matched_exact_strict", "manual_review"))

  fiscal_long <- fiscal_auto %>%
    dplyr::filter(match_status == "matched_exact_strict") %>%
    dplyr::select(cod_mun, uf_sigla, ano, municipio_nome_original, nome_municipio, classe_aptidao, vtn_fiscal_ha, source_name, row_number) %>%
    dplyr::distinct(cod_mun, ano, classe_aptidao, .keep_all = TRUE)

  fiscal_unmatched <- fiscal_auto %>%
    dplyr::filter(match_status == "manual_review") %>%
    dplyr::distinct(uf_sigla, municipio_nome_original, municipio_nome_norm_strict, municipio_nome_norm_loose, source_name, row_number)

  fiscal_suggestions <- tibble::tibble()
  if (STRINGDIST_OK && nrow(fiscal_unmatched) > 0) {
    build_manual_suggestions <- function(unmatched_df, dict_df, top_n = 5) {
      out <- lapply(seq_len(nrow(unmatched_df)), function(i) {
        target_uf <- unmatched_df$uf_sigla[i]
        target_name <- unmatched_df$municipio_nome_norm_loose[i]
        cands <- dict_df %>% dplyr::filter(uf_sigla == target_uf)
        if (nrow(cands) == 0) return(NULL)
        dists <- stringdist::stringdist(target_name, cands$nome_norm_loose, method = "jw", p = 0.1)
        ord <- order(dists)
        keep <- ord[seq_len(min(top_n, length(ord)))]
        tibble::tibble(
          uf_sigla = target_uf,
          municipio_nome_original = unmatched_df$municipio_nome_original[i],
          municipio_nome_norm_strict = unmatched_df$municipio_nome_norm_strict[i],
          municipio_nome_norm_loose = target_name,
          candidato_nome = cands$nome_municipio[keep],
          candidato_cod_mun = cands$cod_mun[keep],
          candidato_source = cands$source_dict[keep],
          distancia_jw = dists[keep]
        )
      })
      dplyr::bind_rows(out)
    }
    fiscal_suggestions <- build_manual_suggestions(fiscal_unmatched, dict_combined)
  }

  fiscal_wide <- fiscal_long %>%
    dplyr::mutate(classe_var = vapply(classe_aptidao, normalize_class_label, FUN.VALUE = character(1))) %>%
    dplyr::select(cod_mun, uf_sigla, ano, classe_var, vtn_fiscal_ha) %>%
    tidyr::pivot_wider(names_from = classe_var, values_from = vtn_fiscal_ha, values_fn = function(x) mean(x, na.rm = TRUE))

  productive_vars <- intersect(
    c("lavoura_aptidao_boa", "lavoura_aptidao_regular", "lavoura_aptidao_restrita", "pastagem_plantada", "silvicultura_ou_pastagem_natural"),
    names(fiscal_wide)
  )

  if (length(productive_vars) > 0) {
    fiscal_wide <- fiscal_wide %>%
      dplyr::mutate(
        vtn_fiscal_media_produtiva_ha = {
          m <- as.matrix(dplyr::select(., dplyr::all_of(productive_vars)))
          out <- rowMeans(m, na.rm = TRUE)
          out[is.nan(out)] <- NA_real_
          out
        }
      )
  } else {
    fiscal_wide$vtn_fiscal_media_produtiva_ha <- NA_real_
  }

  fiscal_long <- check_duplicates(fiscal_long, c("cod_mun", "ano", "classe_aptidao"), "vtn_fiscal_long", strict = STRICT_DUPLICATES)
  fiscal_wide <- check_duplicates(fiscal_wide, c("cod_mun", "ano"), "vtn_fiscal_wide", strict = STRICT_DUPLICATES)

  save_csv_xlsx(fiscal_long, file.path(PROJECT_DIR, "dados_tratados", "vtn_fiscal_long"))
  save_csv_xlsx(fiscal_wide, file.path(PROJECT_DIR, "dados_tratados", "vtn_fiscal_wide"))
  save_csv_xlsx(fiscal_unmatched, file.path(PROJECT_DIR, "resultados", "vtn_fiscal_nao_casados"))
  save_csv_xlsx(fiscal_suggestions, file.path(PROJECT_DIR, "resultados", "vtn_fiscal_sugestoes"))
  save_csv_xlsx(dict_ambiguous_strict, file.path(PROJECT_DIR, "resultados", "dicionario_municipios_ambiguos"))

  list(
    vtn_fiscal_long = fiscal_long,
    vtn_fiscal_wide = fiscal_wide,
    vtn_fiscal_nao_casados = fiscal_unmatched,
    vtn_fiscal_sugestoes = fiscal_suggestions
  )
}

###############################################################################
# 4) DOWNLOAD SIDRA — ESTRATÉGIA V6 PRESERVADA
###############################################################################

build_city_chunks <- function(municipio_dict_incra, max_cities_per_chunk = 150L) {
  mun <- municipio_dict_incra %>%
    dplyr::transmute(cod_mun = as.integer(cod_mun), uf_num = substr(sprintf("%07d", cod_mun), 1, 2)) %>%
    dplyr::filter(!is.na(cod_mun), !is.na(uf_num))

  split(mun$cod_mun, mun$uf_num) %>%
    lapply(function(v) split_vector(sort(unique(v)), max_cities_per_chunk))
}

safe_get_sidra_chunk <- function(table_id, variables, year, city_codes, classific = NULL, category = NULL) {
  args <- list(
    x = table_id,
    variable = variables,
    period = as.character(year),
    geo = "City",
    geo.filter = list("City" = city_codes),
    header = TRUE,
    format = 4
  )
  if (!is.null(classific)) args$classific <- classific
  if (!is.null(category)) args$category <- category
  do.call(sidrar_get_retry, args)
}

build_public_panel <- function(municipio_dict_incra) {
  log_msg("MÓDULO 4 — Download SIDRA v8.")

  search_terms <- c(
    "Produção Agrícola Municipal valor da produção área colhida",
    "Produto Interno Bruto dos Municípios valor adicionado bruto agropecuária"
  )
  search_dump <- lapply(search_terms, function(tt) tryCatch(sidrar::search_sidra(tt), error = function(e) paste("ERRO:", e$message)))
  search_lines <- unlist(purrr::imap(search_dump, ~ c(paste0("### TERMO: ", search_terms[as.integer(.y)]), capture.output(print(.x)), "")))
  save_text(search_lines, file.path(PROJECT_DIR, "tabelas", "busca_sidra.txt"))

  table_choices <- tibble::tibble(
    bloco = c("PAM", "PIB"),
    aggregate_id = c(5457L, 5938L),
    variaveis = c("214,216", "37,513"),
    classificacao = c("sem_total_fixado; agrega ex post por produto", ""),
    origem = "fallback_validado_v8"
  )
  save_csv_xlsx(table_choices, file.path(PROJECT_DIR, "tabelas", "tabelas_escolhidas"))

  city_chunks_pam <- build_city_chunks(municipio_dict_incra, max_cities_per_chunk = 80L)
  city_chunks_pib <- build_city_chunks(municipio_dict_incra, max_cities_per_chunk = 150L)

  pam_parts <- list(); pam_log <- list(); ip <- 0L; il <- 0L
  for (yr in ANOS_PUBLICOS_ALVO) {
    log_msg("  PAM — ano ", yr)
    for (uf in names(city_chunks_pam)) {
      chunks <- city_chunks_pam[[uf]]
      log_msg("    UF ", uf, " | chunks = ", length(chunks))
      for (k in seq_along(chunks)) {
        chk <- chunks[[k]]
        ck_path <- file.path(PROJECT_DIR, "dados_tratados", "checkpoints", sprintf("pam_%s_%s_chunk%03d.csv", yr, uf, k))
        if (file.exists(ck_path)) {
          part <- readr::read_csv(ck_path, show_col_types = FALSE)
          ip <- ip + 1L; pam_parts[[ip]] <- part
          il <- il + 1L; pam_log[[il]] <- tibble::tibble(ano = yr, uf = uf, chunk = k, n_cidades = length(chk), status = "checkpoint")
          next
        }
        res <- tryCatch(safe_get_sidra_chunk(5457L, c(214, 216), yr, chk), error = function(e) e)
        if (inherits(res, "error")) {
          il <- il + 1L; pam_log[[il]] <- tibble::tibble(ano = yr, uf = uf, chunk = k, n_cidades = length(chk), status = paste("erro:", res$message)); next
        }
        part <- tryCatch(extract_sidrar_pam_allproducts(res), error = function(e) e)
        if (inherits(part, "error")) {
          il <- il + 1L; pam_log[[il]] <- tibble::tibble(ano = yr, uf = uf, chunk = k, n_cidades = length(chk), status = paste("erro_parse:", part$message)); next
        }
        readr::write_csv(part, ck_path)
        ip <- ip + 1L; pam_parts[[ip]] <- part
        il <- il + 1L; pam_log[[il]] <- tibble::tibble(ano = yr, uf = uf, chunk = k, n_cidades = length(chk), status = "ok")
      }
    }
  }
  pam_chunk_log <- dplyr::bind_rows(pam_log)
  save_csv_xlsx(pam_chunk_log, file.path(PROJECT_DIR, "resultados", "pam_chunk_log"))

  pam_panel <- NULL
  if (length(pam_parts) > 0) {
    pam_raw <- data.table::rbindlist(pam_parts, fill = TRUE, use.names = TRUE) %>% tibble::as_tibble()
    pam_raw <- pam_raw %>% dplyr::group_by(cod_mun, ano, variavel_codigo) %>% dplyr::summarise(valor = if (all(is.na(valor))) NA_real_ else sum(valor, na.rm = TRUE), .groups = "drop") %>% tidyr::pivot_wider(names_from = variavel_codigo, values_from = valor)
    pam_raw <- ensure_cols(pam_raw, c("214", "216"))
    pam_panel <- pam_raw %>% dplyr::transmute(cod_mun, ano, vbp_agro = as.numeric(`214`) * 1000, area_agro = as.numeric(`216`)) %>% dplyr::filter(ano %in% ANOS_PUBLICOS_ALVO)
    save_csv_xlsx(pam_panel, file.path(PROJECT_DIR, "dados_tratados", "painel_pam"))
  }

  pib_parts <- list(); pib_log <- list(); ip <- 0L; il <- 0L
  for (yr in ANOS_PIB_BRUTOS) {
    log_msg("  PIB — ano ", yr)
    for (uf in names(city_chunks_pib)) {
      chunks <- city_chunks_pib[[uf]]
      log_msg("    UF ", uf, " | chunks = ", length(chunks))
      for (k in seq_along(chunks)) {
        chk <- chunks[[k]]
        part_var <- list(); ok_chunk <- TRUE
        for (varcode in c(37, 513)) {
          log_msg("      variável ", varcode)
          ck_path <- file.path(PROJECT_DIR, "dados_tratados", "checkpoints", sprintf("pib_%s_%s_var%s_chunk%03d.csv", yr, uf, varcode, k))
          if (file.exists(ck_path)) {
            part_var[[as.character(varcode)]] <- readr::read_csv(ck_path, show_col_types = FALSE)
            next
          }
          res <- tryCatch(safe_get_sidra_chunk(5938L, varcode, yr, chk), error = function(e) e)
          if (inherits(res, "error")) {
            ok_chunk <- FALSE
            il <- il + 1L; pib_log[[il]] <- tibble::tibble(ano = yr, uf = uf, chunk = k, variavel = varcode, n_cidades = length(chk), status = paste("erro:", res$message)); next
          }
          part <- tryCatch(extract_sidrar_common(res), error = function(e) e)
          if (inherits(part, "error")) {
            ok_chunk <- FALSE
            il <- il + 1L; pib_log[[il]] <- tibble::tibble(ano = yr, uf = uf, chunk = k, variavel = varcode, n_cidades = length(chk), status = paste("erro_parse:", part$message)); next
          }
          readr::write_csv(part, ck_path)
          part_var[[as.character(varcode)]] <- part
          il <- il + 1L; pib_log[[il]] <- tibble::tibble(ano = yr, uf = uf, chunk = k, variavel = varcode, n_cidades = length(chk), status = "ok")
        }
        if (ok_chunk && length(part_var) > 0) { ip <- ip + 1L; pib_parts[[ip]] <- dplyr::bind_rows(part_var) }
      }
    }
  }
  pib_chunk_log <- dplyr::bind_rows(pib_log)
  save_csv_xlsx(pib_chunk_log, file.path(PROJECT_DIR, "resultados", "pib_chunk_log"))

  pib_raw_panel <- NULL; pib_ctrl <- NULL
  if (length(pib_parts) > 0) {
    pib_raw <- data.table::rbindlist(pib_parts, fill = TRUE, use.names = TRUE) %>% tibble::as_tibble()
    pib_raw <- pib_raw %>% dplyr::group_by(cod_mun, ano, variavel_codigo) %>% dplyr::summarise(valor = if (all(is.na(valor))) NA_real_ else sum(valor, na.rm = TRUE), .groups = "drop") %>% tidyr::pivot_wider(names_from = variavel_codigo, values_from = valor)
    pib_raw <- ensure_cols(pib_raw, c("37", "513"))
    pib_raw_panel <- pib_raw %>% dplyr::transmute(cod_mun, ano, pib_total_raw = as.numeric(`37`) * 1000, vab_agro_raw = as.numeric(`513`) * 1000) %>% dplyr::filter(ano %in% ANOS_PIB_BRUTOS)
    save_csv_xlsx(pib_raw_panel, file.path(PROJECT_DIR, "dados_tratados", "painel_pib_raw"))
    if (USE_INTERPOLATED_PIB_CONTROLS) {
      pib_ctrl <- interpolate_ctrl(pib_raw_panel, c("pib_total_raw", "vab_agro_raw"), ANOS_PUBLICOS_ALVO) %>% dplyr::mutate(pib_total_ctrl = pib_total_raw, vab_agro_ctrl = vab_agro_raw, share_agro_pib_ctrl = dplyr::if_else(!is.na(pib_total_ctrl) & pib_total_ctrl > 0, vab_agro_ctrl / pib_total_ctrl, NA_real_)) %>% dplyr::select(cod_mun, ano, pib_total_ctrl, vab_agro_ctrl, share_agro_pib_ctrl)
    } else {
      pib_ctrl <- pib_raw_panel %>% dplyr::transmute(cod_mun, ano, pib_total_ctrl = pib_total_raw, vab_agro_ctrl = vab_agro_raw, share_agro_pib_ctrl = dplyr::if_else(!is.na(pib_total_raw) & pib_total_raw > 0, vab_agro_raw / pib_total_raw, NA_real_))
    }
    save_csv_xlsx(pib_ctrl, file.path(PROJECT_DIR, "dados_tratados", "painel_pib_ctrl"))
  }

  sidra_bases <- purrr::compact(list(pam_panel, pib_ctrl))
  public_panel <- if (length(sidra_bases) == 0) tibble::tibble(cod_mun = integer(), ano = integer()) else purrr::reduce(sidra_bases, dplyr::full_join, by = c("cod_mun", "ano")) %>% dplyr::distinct(cod_mun, ano, .keep_all = TRUE)
  public_panel <- check_duplicates(public_panel, c("cod_mun", "ano"), "painel_publico_sidra", strict = STRICT_DUPLICATES)
  save_csv_xlsx(public_panel, file.path(PROJECT_DIR, "dados_tratados", "painel_publico_sidra"))

  list(public_panel = public_panel, pam_panel = pam_panel, pib_raw_panel = pib_raw_panel, pib_ctrl = pib_ctrl)
}

###############################################################################
# 5) BASES ANALÍTICAS
###############################################################################

build_analysis_bases <- function(incra_obj, fiscal_obj, public_obj) {
  log_msg("MÓDULO 5 — Construção das bases analíticas.")

  vti_incra_obs <- incra_obj$vti_incra_obs
  vti_incra_proxy_2023 <- incra_obj$vti_incra_proxy_2023
  vtn_fiscal_wide <- fiscal_obj$vtn_fiscal_wide
  public_panel <- public_obj$public_panel

  panel_incra <- vti_incra_obs %>%
    dplyr::left_join(public_panel, by = c("cod_mun", "ano")) %>%
    dplyr::distinct(cod_mun, ano, .keep_all = TRUE) %>%
    add_territory_info()

  panel_incra <- check_duplicates(panel_incra, c("cod_mun", "ano"), "panel_incra", strict = STRICT_DUPLICATES)
  panel_incra <- ensure_cols(panel_incra, c("vbp_agro", "area_agro", "pib_total_ctrl", "vab_agro_ctrl", "share_agro_pib_ctrl"))

  panel_incra <- panel_incra %>%
    dplyr::mutate(
      vprod_ha = dplyr::if_else(!is.na(vbp_agro) & !is.na(area_agro) & area_agro > 0, vbp_agro / area_agro, NA_real_),
      log_vti_incra_ha = dplyr::if_else(!is.na(vti_incra_ha) & vti_incra_ha > 0, log(vti_incra_ha), NA_real_),
      log_vprod_ha = dplyr::if_else(!is.na(vprod_ha) & vprod_ha > 0, log(vprod_ha), NA_real_),
      gap_incra_fund = log_vti_incra_ha - log_vprod_ha,
      log_pib_total_ctrl = dplyr::if_else(!is.na(pib_total_ctrl) & pib_total_ctrl > 0, log(pib_total_ctrl), NA_real_)
    )

  panel_incra_winsor <- panel_incra %>%
    dplyr::mutate(
      vti_incra_ha_w = winsorize_vec(vti_incra_ha),
      vprod_ha_w = winsorize_vec(vprod_ha),
      log_vti_incra_ha_w = dplyr::if_else(!is.na(vti_incra_ha_w) & vti_incra_ha_w > 0, log(vti_incra_ha_w), NA_real_),
      log_vprod_ha_w = dplyr::if_else(!is.na(vprod_ha_w) & vprod_ha_w > 0, log(vprod_ha_w), NA_real_),
      gap_incra_fund_w = log_vti_incra_ha_w - log_vprod_ha_w
    )

  panel_differences <- panel_incra %>%
    dplyr::arrange(cod_mun, ano) %>%
    dplyr::group_by(cod_mun) %>%
    dplyr::mutate(
      periodo_diff = paste0(dplyr::lag(ano), "_", ano),
      delta_log_vti_incra_ha = log_vti_incra_ha - dplyr::lag(log_vti_incra_ha),
      delta_log_vprod_ha = log_vprod_ha - dplyr::lag(log_vprod_ha),
      delta_share_agro_pib_ctrl = share_agro_pib_ctrl - dplyr::lag(share_agro_pib_ctrl),
      delta_log_pib_total_ctrl = log_pib_total_ctrl - dplyr::lag(log_pib_total_ctrl)
    ) %>%
    dplyr::ungroup() %>%
    dplyr::filter(!is.na(periodo_diff), !is.na(delta_log_vti_incra_ha), !is.na(delta_log_vprod_ha))

  public_2023 <- public_panel %>% dplyr::filter(ano == ANO_FISCAL)

  cross_2023_all <- public_2023 %>%
    dplyr::left_join(vti_incra_proxy_2023 %>% dplyr::select(cod_mun, ano, vti_incra_2023_interp_ha), by = c("cod_mun", "ano")) %>%
    dplyr::left_join(vtn_fiscal_wide, by = c("cod_mun", "ano")) %>%
    dplyr::distinct(cod_mun, .keep_all = TRUE) %>%
    add_territory_info()

  cross_2023_all <- check_duplicates(cross_2023_all, c("cod_mun", "ano"), "cross_2023_all", strict = STRICT_DUPLICATES)
  cross_2023_all <- ensure_cols(cross_2023_all, c(
    "vbp_agro", "area_agro", "pib_total_ctrl", "vab_agro_ctrl", "share_agro_pib_ctrl",
    "lavoura_aptidao_boa", "lavoura_aptidao_regular", "lavoura_aptidao_restrita",
    "pastagem_plantada", "silvicultura_ou_pastagem_natural", "vtn_fiscal_media_produtiva_ha",
    "vti_incra_2023_interp_ha"
  ))

  cross_2023_all <- cross_2023_all %>%
    dplyr::mutate(
      vprod_ha = dplyr::if_else(!is.na(vbp_agro) & !is.na(area_agro) & area_agro > 0, vbp_agro / area_agro, NA_real_),
      log_vprod_ha = dplyr::if_else(!is.na(vprod_ha) & vprod_ha > 0, log(vprod_ha), NA_real_),
      log_vti_incra_2023_interp_ha = dplyr::if_else(!is.na(vti_incra_2023_interp_ha) & vti_incra_2023_interp_ha > 0, log(vti_incra_2023_interp_ha), NA_real_),
      log_vtn_lavoura_boa_ha = dplyr::if_else(!is.na(lavoura_aptidao_boa) & lavoura_aptidao_boa > 0, log(lavoura_aptidao_boa), NA_real_),
      log_vtn_pastagem_ha = dplyr::if_else(!is.na(pastagem_plantada) & pastagem_plantada > 0, log(pastagem_plantada), NA_real_),
      log_vtn_media_produtiva_ha = dplyr::if_else(!is.na(vtn_fiscal_media_produtiva_ha) & vtn_fiscal_media_produtiva_ha > 0, log(vtn_fiscal_media_produtiva_ha), NA_real_),
      gap_incra_fund_2023 = log_vti_incra_2023_interp_ha - log_vprod_ha,
      gap_fiscal_lavoura_incra = log_vtn_lavoura_boa_ha - log_vti_incra_2023_interp_ha,
      gap_fiscal_lavoura_fund = log_vtn_lavoura_boa_ha - log_vprod_ha,
      gap_fiscal_pastagem_incra = log_vtn_pastagem_ha - log_vti_incra_2023_interp_ha,
      gap_fiscal_pastagem_fund = log_vtn_pastagem_ha - log_vprod_ha,
      gap_fiscal_media_incra = log_vtn_media_produtiva_ha - log_vti_incra_2023_interp_ha,
      gap_fiscal_media_fund = log_vtn_media_produtiva_ha - log_vprod_ha,
      log_pib_total_ctrl = dplyr::if_else(!is.na(pib_total_ctrl) & pib_total_ctrl > 0, log(pib_total_ctrl), NA_real_),
      tem_fiscal = dplyr::if_else(
        !is.na(lavoura_aptidao_boa) | !is.na(pastagem_plantada) | !is.na(vtn_fiscal_media_produtiva_ha),
        1L, 0L
      )
    )

  cross_2023_fiscal <- cross_2023_all %>% dplyr::filter(tem_fiscal == 1L)

  selection_summary <- cross_2023_all %>%
    dplyr::group_by(tem_fiscal) %>%
    dplyr::summarise(
      n_municipios = dplyr::n(),
      media_log_vprod = mean(log_vprod_ha, na.rm = TRUE),
      media_share_agro = mean(share_agro_pib_ctrl, na.rm = TRUE),
      media_log_pib = mean(log_pib_total_ctrl, na.rm = TRUE),
      .groups = "drop"
    )

  save_csv_xlsx(panel_incra, file.path(PROJECT_DIR, "dados_tratados", "panel_incra"))
  save_csv_xlsx(panel_incra_winsor, file.path(PROJECT_DIR, "dados_tratados", "panel_incra_winsor"))
  save_csv_xlsx(panel_differences, file.path(PROJECT_DIR, "dados_tratados", "panel_incra_differences"))
  save_csv_xlsx(cross_2023_all, file.path(PROJECT_DIR, "dados_tratados", "cross_2023_all"))
  save_csv_xlsx(cross_2023_fiscal, file.path(PROJECT_DIR, "dados_tratados", "cross_2023_fiscal"))
  save_csv_xlsx(selection_summary, file.path(PROJECT_DIR, "resultados", "selection_summary_2023"))

  list(
    panel_incra = panel_incra,
    panel_incra_winsor = panel_incra_winsor,
    panel_differences = panel_differences,
    cross_2023_all = cross_2023_all,
    cross_2023_fiscal = cross_2023_fiscal
  )
}

###############################################################################
# 6) TABELAS, GRÁFICOS E MODELOS
###############################################################################

run_analysis <- function(bases_obj) {
  log_msg("MÓDULO 6 — Tabelas, gráficos e modelos.")

  panel_incra <- bases_obj$panel_incra
  panel_incra_winsor <- bases_obj$panel_incra_winsor
  panel_differences <- bases_obj$panel_differences
  cross_2023_all <- bases_obj$cross_2023_all
  cross_2023_fiscal <- bases_obj$cross_2023_fiscal

  vars_panel <- c("vti_incra_ha", "vprod_ha", "log_vti_incra_ha", "log_vprod_ha", "gap_incra_fund", "share_agro_pib_ctrl", "log_pib_total_ctrl")
  vars_cross <- c("vti_incra_2023_interp_ha", "lavoura_aptidao_boa", "pastagem_plantada", "vtn_fiscal_media_produtiva_ha", "vprod_ha", "gap_incra_fund_2023", "gap_fiscal_lavoura_incra", "gap_fiscal_lavoura_fund", "gap_fiscal_media_incra", "gap_fiscal_media_fund")

  panel_desc <- desc_stats(panel_incra, vars_panel)
  cross_desc <- desc_stats(cross_2023_fiscal, vars_cross)
  save_csv_xlsx(panel_desc, file.path(PROJECT_DIR, "resultados", "descritiva_panel_incra"))
  save_csv_xlsx(cross_desc, file.path(PROJECT_DIR, "resultados", "descritiva_cross_2023"))

  corr_panel_vars <- c("log_vti_incra_ha", "log_vprod_ha", "gap_incra_fund", "share_agro_pib_ctrl", "log_pib_total_ctrl")
  corr_panel_vars <- corr_panel_vars[sapply(corr_panel_vars, function(v) v %in% names(panel_incra) && sum(!is.na(panel_incra[[v]])) > 20)]
  if (length(corr_panel_vars) >= 2) {
    corr_panel <- stats::cor(panel_incra[, corr_panel_vars], use = "pairwise.complete.obs")
    save_csv_xlsx(as.data.frame(corr_panel) %>% dplyr::mutate(variavel = rownames(corr_panel), .before = 1), file.path(PROJECT_DIR, "resultados", "correlacao_panel_incra"))
    png(file.path(PROJECT_DIR, "figuras", "correlacao_panel_incra.png"), 1000, 1000)
    corrplot::corrplot(corr_panel, method = "color", type = "upper", tl.cex = 0.8, addCoef.col = "black", number.cex = 0.6)
    dev.off()
  }

  if (sum(!is.na(panel_incra$gap_incra_fund)) > 20) {
    p <- ggplot2::ggplot(panel_incra, ggplot2::aes(x = gap_incra_fund)) + ggplot2::geom_histogram(bins = 60, fill = "#2c6e49", color = "white", alpha = 0.85) + ggplot2::geom_vline(xintercept = 0, linetype = "dashed", color = "red") + ggplot2::theme_minimal(base_size = 13) + ggplot2::labs(title = "Gap INCRA-fundamental", x = "Gap (log)", y = "Frequência")
    ggplot2::ggsave(file.path(PROJECT_DIR, "figuras", "hist_gap_incra_fund.png"), p, width = 8, height = 5, dpi = 300)
  }

  d_scatter <- panel_incra %>% dplyr::filter(!is.na(log_vti_incra_ha), !is.na(log_vprod_ha))
  if (nrow(d_scatter) > 20) {
    p <- ggplot2::ggplot(d_scatter, ggplot2::aes(x = log_vprod_ha, y = log_vti_incra_ha)) + ggplot2::geom_point(alpha = 0.10, size = 0.5, color = "#2c6e49") + ggplot2::geom_smooth(method = "lm", se = TRUE, color = "#d62828") + ggplot2::geom_abline(slope = 1, intercept = 0, linetype = "dashed", color = "grey40") + ggplot2::theme_minimal(base_size = 13) + ggplot2::labs(title = "VTI INCRA vs valor produtivo", x = "log(vprod_ha)", y = "log(vti_incra_ha)")
    ggplot2::ggsave(file.path(PROJECT_DIR, "figuras", "scatter_vti_vs_vprod.png"), p, width = 8, height = 6, dpi = 300)
  }

  model_data <- function(df, vars, min_n = 50) {
    keep <- stats::complete.cases(df[, vars, drop = FALSE])
    out <- df[keep, , drop = FALSE]
    if (nrow(out) < min_n) return(NULL)
    out
  }

  models_a <- list()
  da1 <- model_data(panel_incra, c("log_vti_incra_ha", "log_vprod_ha"), min_n = 200)
  if (!is.null(da1)) models_a[["A1 OLS pooled"]] <- safe_feols(log_vti_incra_ha ~ log_vprod_ha + i(ano) + i(regiao), da1, "A1 OLS pooled", vcov_arg = "hetero")
  da2 <- model_data(panel_incra, c("log_vti_incra_ha", "log_vprod_ha"), min_n = 200)
  if (!is.null(da2) && dplyr::n_distinct(da2$cod_mun) > 50 && dplyr::n_distinct(da2$ano) > 1) models_a[["A2 FE municipal+ano"]] <- safe_feols(log_vti_incra_ha ~ log_vprod_ha | cod_mun + ano, da2, "A2 FE municipal+ano")
  da3 <- model_data(panel_incra, c("gap_incra_fund"), min_n = 200)
  if (!is.null(da3) && dplyr::n_distinct(da3$cod_mun) > 50 && dplyr::n_distinct(da3$ano) > 1) models_a[["A3 Gap FE"]] <- safe_feols(gap_incra_fund ~ 1 | cod_mun + ano, da3, "A3 Gap FE")
  da4 <- model_data(panel_differences, c("delta_log_vti_incra_ha", "delta_log_vprod_ha"), min_n = 100)
  if (!is.null(da4)) models_a[["A4 Primeiras diferenças"]] <- safe_feols(delta_log_vti_incra_ha ~ delta_log_vprod_ha + i(periodo_diff), da4, "A4 Primeiras diferenças", vcov_arg = "hetero")
  da5 <- model_data(panel_incra_winsor, c("log_vti_incra_ha_w", "log_vprod_ha_w"), min_n = 200)
  if (!is.null(da5) && dplyr::n_distinct(da5$cod_mun) > 50 && dplyr::n_distinct(da5$ano) > 1) models_a[["A5 FE winsor"]] <- safe_feols(log_vti_incra_ha_w ~ log_vprod_ha_w | cod_mun + ano, da5, "A5 FE winsor")
  models_a <- purrr::compact(models_a)
  write_model_outputs(models_a, file.path(PROJECT_DIR, "resultados", "modelos_bloco_a"), "Bloco A — Painel curto INCRA")

  models_b <- list()
  specs <- list(list(dep = "log_vtn_lavoura_boa_ha", gap_incra = "gap_fiscal_lavoura_incra", gap_fund = "gap_fiscal_lavoura_fund", nome = "lavoura_boa"), list(dep = "log_vtn_pastagem_ha", gap_incra = "gap_fiscal_pastagem_incra", gap_fund = "gap_fiscal_pastagem_fund", nome = "pastagem"), list(dep = "log_vtn_media_produtiva_ha", gap_incra = "gap_fiscal_media_incra", gap_fund = "gap_fiscal_media_fund", nome = "media_produtiva"))
  for (sp in specs) {
    db_lvl <- model_data(cross_2023_fiscal, c(sp$dep, "log_vprod_ha"), min_n = 100)
    if (!is.null(db_lvl)) models_b[[paste0("B_", sp$nome, "_nivel")]] <- safe_feols(as.formula(paste(sp$dep, "~ log_vprod_ha + i(regiao)")), db_lvl, paste0("B nível ", sp$nome), vcov_arg = "hetero")
    db_gi <- model_data(cross_2023_fiscal, c(sp$gap_incra), min_n = 100)
    if (!is.null(db_gi)) models_b[[paste0("B_", sp$nome, "_gap_incra")]] <- safe_feols(as.formula(paste(sp$gap_incra, "~ i(regiao)")), db_gi, paste0("B gap incra ", sp$nome), vcov_arg = "hetero")
    db_gf <- model_data(cross_2023_fiscal, c(sp$gap_fund), min_n = 100)
    if (!is.null(db_gf)) models_b[[paste0("B_", sp$nome, "_gap_fund")]] <- safe_feols(as.formula(paste(sp$gap_fund, "~ i(regiao)")), db_gf, paste0("B gap fund ", sp$nome), vcov_arg = "hetero")
  }
  sel_data <- cross_2023_all %>% dplyr::filter(!is.na(tem_fiscal), !is.na(log_pib_total_ctrl), !is.na(regiao))
  if (nrow(sel_data) >= 100 && dplyr::n_distinct(sel_data$tem_fiscal) > 1 && dplyr::n_distinct(sel_data$regiao) > 1) {
    m_sel <- tryCatch(stats::glm(tem_fiscal ~ log_pib_total_ctrl + factor(regiao), data = sel_data, family = stats::binomial(link = "logit")), error = function(e) { log_msg("Falha no logit de seleção: ", e$message); NULL })
    if (!is.null(m_sel)) models_b[["C_selecao_logit"]] <- m_sel
  }
  models_b <- purrr::compact(models_b)
  write_model_outputs(models_b, file.path(PROJECT_DIR, "resultados", "modelos_bloco_b"), "Bloco B/C — Cross-section fiscal 2023 e seleção")

  invisible(list(models_a = models_a, models_b = models_b))
}

###############################################################################
# 7) ESPACIAL
###############################################################################

run_spatial <- function(bases_obj) {
  log_msg("MÓDULO 7 — Análise espacial.")

  if (!SPATIAL_OK) {
    log_msg("  Bloco espacial indisponível. geobr/sf/spdep não carregados.")
    return(invisible(NULL))
  }

  out <- tryCatch({
    panel_incra <- bases_obj$panel_incra
    muni_obj <- geobr::read_municipality(code_muni = "all", year = 2020, simplified = TRUE, showProgress = FALSE)
    if (is.null(muni_obj) || !inherits(muni_obj, "sf")) stop("geobr::read_municipality retornou objeto inválido.")
    muni_sf <- muni_obj %>% dplyr::mutate(cod_mun = as.integer(code_muni))

    ano_vti <- max(panel_incra$ano[!is.na(panel_incra$vti_incra_ha)], na.rm = TRUE)
    df_vti <- panel_incra %>%
      dplyr::filter(ano == ano_vti) %>%
      dplyr::select(cod_mun, log_vti_incra_ha, gap_incra_fund, log_vprod_ha, share_agro_pib_ctrl, log_pib_total_ctrl)

    spatial_sf <- muni_sf %>% dplyr::left_join(df_vti, by = "cod_mun")

    p_map <- ggplot2::ggplot(spatial_sf) +
      ggplot2::geom_sf(ggplot2::aes(fill = gap_incra_fund), color = NA) +
      ggplot2::scale_fill_gradient2(low = "#2166ac", mid = "white", high = "#b2182b", midpoint = 0, na.value = "grey90") +
      ggplot2::theme_void() +
      ggplot2::labs(title = paste("Gap INCRA-fundamental —", ano_vti), fill = "Gap")
    ggplot2::ggsave(file.path(PROJECT_DIR, "figuras", "mapa_gap_incra_fund.png"), p_map, width = 10, height = 8, dpi = 300)

    run_moran <- function(sf_obj, value_col, method = c("knn", "queen"), k = 5) {
      method <- match.arg(method)
      sf_sub <- sf_obj[!is.na(sf_obj[[value_col]]), ]
      if (nrow(sf_sub) < 50) return(NULL)

      if (method == "knn") {
        coords <- sf::st_coordinates(sf::st_centroid(sf_sub))
        nb <- spdep::knn2nb(spdep::knearneigh(coords, k = k), sym = TRUE)
        lw <- spdep::nb2listw(nb, style = "W")
      } else {
        nb0 <- spdep::poly2nb(sf_sub, queen = TRUE)
        keep <- spdep::card(nb0) > 0
        sf_sub <- sf_sub[keep, ]
        nb <- spdep::poly2nb(sf_sub, queen = TRUE)
        lw <- spdep::nb2listw(nb, style = "W", zero.policy = TRUE)
      }

      mt <- spdep::moran.test(sf_sub[[value_col]], lw, zero.policy = TRUE)
      tibble::tibble(
        ano = ano_vti,
        variavel = value_col,
        metodo = method,
        moran_i = unname(mt$estimate[1]),
        expectativa = unname(mt$estimate[2]),
        z_score = unname(mt$statistic),
        p_valor = mt$p.value
      )
    }

    moran_df <- dplyr::bind_rows(
      run_moran(spatial_sf, "log_vti_incra_ha", "knn"),
      run_moran(spatial_sf, "log_vti_incra_ha", "queen"),
      run_moran(spatial_sf, "gap_incra_fund", "knn"),
      run_moran(spatial_sf, "gap_incra_fund", "queen")
    )

    if (nrow(moran_df) > 0) save_csv_xlsx(moran_df, file.path(PROJECT_DIR, "resultados", "moran"))

    if (SAR_OK) {
      tryCatch({
        spatial_nonmiss <- spatial_sf %>%
          dplyr::filter(!is.na(log_vti_incra_ha), !is.na(log_vprod_ha), !is.na(share_agro_pib_ctrl), !is.na(log_pib_total_ctrl))
        if (nrow(spatial_nonmiss) >= 100) {
          coords <- sf::st_coordinates(sf::st_centroid(spatial_nonmiss))
          nb <- spdep::knn2nb(spdep::knearneigh(coords, k = 5), sym = TRUE)
          lw <- spdep::nb2listw(nb, style = "W")
          sar_model <- spatialreg::lagsarlm(
            log_vti_incra_ha ~ log_vprod_ha + share_agro_pib_ctrl + log_pib_total_ctrl,
            data = sf::st_drop_geometry(spatial_nonmiss),
            listw = lw
          )
          capture.output(summary(sar_model), file = file.path(PROJECT_DIR, "resultados", "modelo_sar.txt"))
        }
      }, error = function(e) log_msg("  SAR falhou: ", e$message))
    }

    tryCatch({
      sf::st_write(spatial_sf, file.path(PROJECT_DIR, "dados_tratados", "base_espacial.gpkg"), delete_dsn = TRUE, quiet = TRUE)
    }, error = function(e) log_msg("  GeoPackage falhou: ", e$message))

    log_msg("  Bloco espacial concluído.")
    invisible(TRUE)
  }, error = function(e) {
    log_msg("  Bloco espacial falhou: ", e$message)
    invisible(FALSE)
  })

  out
}

###############################################################################
# 8) EXECUÇÃO E FINALIZAÇÃO GARANTIDA
###############################################################################

incra_obj <- etl_vti_incra()
fiscal_obj <- etl_vtn_fiscal(incra_obj$municipio_dict_incra)
public_obj <- build_public_panel(incra_obj$municipio_dict_incra)
bases_obj <- build_analysis_bases(incra_obj, fiscal_obj, public_obj)

coverage_table <- dplyr::bind_rows(
  coverage_of(incra_obj$vti_incra_obs, "vti_incra_obs"),
  coverage_of(incra_obj$vti_incra_proxy_2023, "vti_incra_proxy_2023"),
  coverage_of(fiscal_obj$vtn_fiscal_long, "vtn_fiscal_long"),
  coverage_of(fiscal_obj$vtn_fiscal_wide, "vtn_fiscal_wide"),
  coverage_of(public_obj$public_panel, "public_panel_sidra"),
  coverage_of(bases_obj$panel_incra, "panel_incra"),
  coverage_of(bases_obj$cross_2023_all, "cross_2023_all"),
  coverage_of(bases_obj$cross_2023_fiscal, "cross_2023_fiscal")
)
save_csv_xlsx(coverage_table, file.path(PROJECT_DIR, "resultados", "cobertura_geral"))
log_msg("Arquivo final escrito: resultados/cobertura_geral.csv")

analysis_ok <- tryCatch({
  run_analysis(bases_obj)
  TRUE
}, error = function(e) {
  log_msg("MÓDULO 6 falhou: ", e$message)
  FALSE
})

spatial_ok <- tryCatch({
  run_spatial(bases_obj)
  TRUE
}, error = function(e) {
  log_msg("MÓDULO 7 falhou fora do wrapper: ", e$message)
  FALSE
})

summary_lines <- c(
  "RESUMO DA EXECUÇÃO",
  paste("Diretório do projeto:", PROJECT_DIR),
  paste("Anos observados do INCRA:", paste(ANOS_INCRA, collapse = ", ")),
  paste("Ano fiscal:", ANO_FISCAL),
  paste("USE_INTERPOLATED_PIB_CONTROLS:", USE_INTERPOLATED_PIB_CONTROLS),
  paste("Módulo 6 executado:", analysis_ok),
  paste("Módulo 7 executado:", spatial_ok),
  "",
  "ARQUIVOS-CHAVE ESPERADOS:",
  "- resultados/modelos_bloco_a.html",
  "- resultados/modelos_bloco_b.html",
  "- resultados/cobertura_geral.csv",
  "- resultados/modelos_bloco_a_coeficientes.csv",
  "- resultados/modelos_bloco_b_coeficientes.csv",
  "- dados_tratados/panel_incra.csv",
  "- dados_tratados/cross_2023_fiscal.csv",
  "- resultados/moran.csv (se espacial rodar)",
  "- resultados/modelo_sar.txt (se SAR rodar)"
)
save_text(summary_lines, file.path(PROJECT_DIR, "logs", "resumo_execucao.txt"))
log_msg("Arquivo final escrito: logs/resumo_execucao.txt")
log_msg("Execução concluída com sucesso.")
