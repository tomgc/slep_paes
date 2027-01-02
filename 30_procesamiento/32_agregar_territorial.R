# =============================================================================
# 32_agregar_territorial.R
# -----------------------------------------------------------------------------
# Proyecto : slep_paes
# Proposito: Agregar los DOS FOCOS del panorama al arbol territorial
#            RBD -> comuna -> SLEP -> region -> nacional. El minimo de casos es
#            UMBRAL_SUPRESION_CELDA; desde 2026-12-29 vale 1 (no oculta nada).
#              FOCO COBERTURA: embudo egresados(denominador) -> inscritos ->
#                rendidos -> resultados_validos -> postulantes -> seleccionados,
#                con categoria EXPLICITA de "rezagados" (rinden sin RBD_ENS de
#                egreso vigente).
#              FOCO RENDIMIENTO: distribucion de puntajes por prueba (Competencia
#                Lectora, M1, M2, Ciencias +-TP, Historia), NEM y Ranking, mismo
#                arbol territorial (media ponderada por nº de rendidos).
# Insumos  : 40_salidas/intermedios/paes_{egresados,inscripcion,
#            rendicion_resultados,postulacion_seleccion}.parquet (de 31_)
#            + catalogos territoriales (de 30_).
# Salidas  : 40_salidas/intermedios/paes_cobertura_territorial.parquet
#            40_salidas/intermedios/paes_rendimiento_territorial.parquet
# Fecha    : 2026-07-01
# -----------------------------------------------------------------------------
# Cableado (Fase B) contra la salida real confirmada de 31_leer_normalizar.R.
# Decision de diseno (delegada, ver decisiones/20260701_decision_territorializacion_d_matr.md
# y CLAUDE.md "Ultimos cambios"): ArchivoD (postulacion_seleccion) NO trae rbd
# propio -> se territorializa via join por (id_aux, anio_proceso) contra
# paes_inscripcion (que si trae rbd de egreso; verificado 100% de las
# combinaciones id_aux+anio de ArchivoD existen en ArchivoB). ArchivoMatr
# (matricula universitaria) NO es una etapa de ETAPAS_EMBUDO ni fue pedida por
# el encargo -> queda FUERA del arbol territorial en esta v1; el mismo mecanismo
# de join por id_aux aplicaria si una version futura la necesita.
#
# Reglas mecanicas aplicadas (documentadas, no inventadas):
#   - "rendicion" y "resultados" (embudo) filtran vigencia == "actual": una fila
#     vigencia == "anterior" es un puntaje HEREDADO del proceso previo, no una
#     rendicion de ESTE anio (evita inflar/duplicar el embudo entre anios).
#   - "resultados validos" = rindio el paquete obligatorio (CLEC + M1) este
#     anio. NO implementa el umbral fino de habilitacion a postulacion
#     centralizada (>=458 ptos promedio o 10% superior de notas,
#     contexto_paes.md L.205): PORC_SUP_NOTAS en la base real es un DECIL
#     (0,10,...,100), no un flag binario de "10% superior", y no hay glosa que
#     confirme el mapeo decil->habilitacion -> se habria inventado el corte
#     (B.1). Alcance documentado, no una detencion: el criterio CLEC+M1 esta
#     explicitamente en contexto_paes.md L.105 y es mecanico.
#   - "mate" (INV 2023-2024 sin split, ver 31_) NO cuenta como M1 para
#     resultados_validos: no es homologable a mate1 sin fuente (misma decision
#     que en 31_). Subcuenta documentada, no fabricada.
#   - "seleccion" = estado_pref %in% c(24, 26) ("en lista de seleccionados",
#     "seleccionado en preferencia anterior"; Anexo Estado Preferencia
#     ArchivoD). 25 ("en lista de espera") NO cuenta como seleccionado.
#   - Denominador "egresados": el archivo real trae ~4x mas filas que personas
#     (999.446 filas vs. ~254.750 egresados 2023) porque incluye registros de
#     grados 1-4 medio por estudiante, no solo el anio de egreso; marca_egreso
#     == 1 identifica la fila de egreso efectivo. CONFIRMADO contra glosa
#     oficial: "Esquema de registro bases de Notas y Egresados de Enseñanza
#     Media por estudiante" (Unidad de Estadisticas, Centro de Estudios,
#     Ministerio de Educacion), archivo
#     20_insumos/demre/referencia/<AAAA>/er_notas_y_egresados_ensenanza_media_publ_<AAAA>.pdf
#     (identico en 2023/2024/2025), pagina 3/8, tabla "Variables":
#     "MARCA_EGRESO | Numerico | Indicador si el alumno egresa en el año
#     (solo para alumnos con informacion completa de enseñanza media) |
#     0: No egresa / 1: Egresa". La tabla "Numero de observaciones por año" de
#     la pagina 1/8 reporta "Numero de Egresados de la educacion Media" =
#     254.750 (2023) / 257.261 (2024) / 281.356 (2025) -- coincide EXACTO con
#     la cardinalidad post-filtro `marca_egreso==1` calculada en este script.
#     (El mismo documento tambien confirma nota al pie 2: "Para casos sin
#     informacion de RBD, se asigna el valor 0" -- por eso `rbd=="0"` cae
#     correctamente en "rezagados" via el left_join con `mapa`, sin trato
#     especial en el codigo.)
#   - Sentinela 0 en ptje_nem/ptje_ranking = sin valor calculado (mismo patron
#     que puntaje en 31_; confirmado: rango sin el 0 es 100-1000, la escala
#     PAES exacta) -> se excluye del promedio de rendimiento.
# =============================================================================

library(here)
source(here::here("10_utils", "10_utils.R"))
source(here::here("10_utils", "10_configuracion.R"))   # UMBRAL_SUPRESION_CELDA, ETAPAS_EMBUDO, PRUEBAS_PAES, ETIQUETA_SIN_RBD_VIGENTE
instalar_si_falta(c("here", "dplyr", "tidyr", "arrow"))
library(dplyr)

ruta_int <- function(f) ruta_salidas("intermedios", f)
dir.create(ruta_salidas("intermedios"), recursive = TRUE, showWarnings = FALSE)

# ============================================================================
# Funciones de agregacion territorial (reutilizables por ambos focos)
# ============================================================================

# Expande cada RBD a sus entidades territoriales (comuna, SLEP, region, nacional)
# usando los catalogos. Devuelve un df largo (una fila por rbd x tipo_entidad).
# Los establecimientos sin comuna/region (RBD historico o rezagado) se etiquetan
# como entidad especial de rezagados, NUNCA se descartan.
mapa_territorial <- function(cat_estab, cat_slep) {
  base <- cat_estab |>
    dplyr::transmute(rbd = as.character(rbd),
                     cod_comuna = as.character(cod_com_rbd),
                     cod_region = as.character(cod_reg_rbd))
  slep <- cat_slep |>
    dplyr::distinct(rbd = as.character(rbd), cod_slep = as.character(cod_slep))
  dplyr::left_join(base, slep, by = "rbd")
}

# Marca como suprimido (n -> NA, flag TRUE) todo conteo 0 < n < umbral. Con
# UMBRAL_SUPRESION_CELDA = 1 no se suprime ninguna celda y el cero sigue en cero.
aplicar_supresion <- function(df, col_n = "n", umbral = UMBRAL_SUPRESION_CELDA) {
  n <- df[[col_n]]
  suprimir <- !is.na(n) & n > 0 & n < umbral
  df[["suprimida"]] <- suprimir
  df[[col_n]][suprimir] <- NA_integer_
  df
}

# Agrega un CONTEO (headcount) de personas a los cuatro tipos de entidad
# territorial + rezagados. `df_personas` debe traer una columna `rbd` (RBD_ENS de
# egreso, o NA para rezagados) y las columnas de desglose en `by`.
agregar_conteo_territorial <- function(df_personas, mapa, by = character(0)) {
  d <- dplyr::left_join(df_personas, mapa, by = "rbd")

  rezagados <- d |>
    dplyr::filter(is.na(.data$cod_comuna)) |>
    dplyr::summarise(n = dplyr::n(), .by = dplyr::all_of(by)) |>
    dplyr::mutate(tipo_entidad = "rezagados", cod_entidad = ETIQUETA_SIN_RBD_VIGENTE)

  con_rbd <- d |> dplyr::filter(!is.na(.data$cod_comuna))
  por <- function(tipo, col) {
    con_rbd |>
      dplyr::filter(!is.na(.data[[col]])) |>
      dplyr::summarise(n = dplyr::n(), .by = dplyr::all_of(c(col, by))) |>
      dplyr::rename(cod_entidad = dplyr::all_of(col)) |>
      dplyr::mutate(tipo_entidad = tipo, cod_entidad = as.character(cod_entidad))
  }
  nacional <- con_rbd |>
    dplyr::summarise(n = dplyr::n(), .by = dplyr::all_of(by)) |>
    dplyr::mutate(tipo_entidad = "nacional", cod_entidad = "0")

  dplyr::bind_rows(
    por("comuna", "cod_comuna"), por("slep", "cod_slep"),
    por("region", "cod_region"), nacional, rezagados
  ) |>
    aplicar_supresion("n")
}

# Analogo a agregar_conteo_territorial() pero para un VALOR promedio (puntaje,
# NEM, Ranking) en vez de un headcount. Al ser cada fila una observacion
# persona-indicador, mean(valor_col) por entidad territorial ya queda
# ponderado por nº de observaciones (no hace falta reponderar aparte).
# Si la celda se suprimiera (n < umbral), la media TAMBIEN se enmascara. Con el
# umbral en 1 no ocurre: la media de una sola persona es su puntaje y se publica.
agregar_promedio_territorial <- function(df_personas, mapa, valor_col, by = character(0)) {
  d <- dplyr::left_join(df_personas, mapa, by = "rbd")
  resumir <- function(datos, agrupar_por) {
    datos |>
      dplyr::summarise(
        n = dplyr::n(),
        media = mean(.data[[valor_col]], na.rm = TRUE),
        .by = dplyr::all_of(agrupar_por)
      )
  }

  rezagados <- d |>
    dplyr::filter(is.na(.data$cod_comuna)) |>
    resumir(by) |>
    dplyr::mutate(tipo_entidad = "rezagados", cod_entidad = ETIQUETA_SIN_RBD_VIGENTE)

  con_rbd <- d |> dplyr::filter(!is.na(.data$cod_comuna))
  por <- function(tipo, col) {
    con_rbd |>
      dplyr::filter(!is.na(.data[[col]])) |>
      resumir(c(col, by)) |>
      dplyr::rename(cod_entidad = dplyr::all_of(col)) |>
      dplyr::mutate(tipo_entidad = tipo, cod_entidad = as.character(cod_entidad))
  }
  nacional <- con_rbd |>
    resumir(by) |>
    dplyr::mutate(tipo_entidad = "nacional", cod_entidad = "0")

  dplyr::bind_rows(
    por("comuna", "cod_comuna"), por("slep", "cod_slep"),
    por("region", "cod_region"), nacional, rezagados
  ) |>
    aplicar_supresion("n") |>
    dplyr::mutate(media = dplyr::if_else(.data$suprimida, NA_real_, .data$media))
}

# ============================================================================
# Cohorte por recencia de egreso (dimension nueva: actual / anterior / todas)
# ============================================================================
# "actual"   = generacion fresca: egreso el año inmediatamente previo al proceso
#              (anyo_egreso == anio_proceso - 1). En las bases DEMRE NUNCA hay
#              anyo_egreso == anio_proceso (el proceso de admision P corre a fines
#              de P-1), por eso "actual" es P-1, no P (verificado en los datos).
# "anterior" = generaciones previas: egreso en P-2 o antes, o sin anyo_egreso
#              registrado. Se territorializan por su MISMO rbd de egreso, que
#              ArchivoB conserva aunque el egreso sea de años previos (verificado:
#              1,2M filas con rbd valido mapean al catalogo, sin importar el año
#              de egreso). Corrige el defecto previo: "generaciones anteriores"
#              ya NO es un bucket nacional unico, sino una cohorte cruzada por
#              todo el arbol territorial.
# "todas"    = sin split; reproduce EXACTAMENTE el agregado pre-cohorte del
#              pipeline (== actual + anterior antes de supresion). Se calcula
#              aparte, NO se suma en cliente, para aplicar supresion sobre el
#              conteo real de cada cohorte (una celda "todas" no suprimida puede
#              tener una cohorte componente suprimida, y viceversa).
clasificar_cohorte <- function(anyo_egreso, anio_proceso) {
  dplyr::if_else(!is.na(anyo_egreso) & anyo_egreso == anio_proceso - 1L,
                 "actual", "anterior")
}

# `df_personas` debe traer la columna `cohorte` (actual/anterior). Emite las 3
# cohortes (actual, anterior, todas) con supresion aplicada a cada una.
agregar_conteo_cohorte <- function(df_personas, mapa, by_base) {
  por   <- agregar_conteo_territorial(df_personas, mapa, by = c(by_base, "cohorte"))
  todas <- agregar_conteo_territorial(df_personas, mapa, by = by_base) |>
    dplyr::mutate(cohorte = "todas")
  dplyr::bind_rows(por, todas)
}
agregar_promedio_cohorte <- function(df_personas, mapa, valor_col, by_base) {
  por   <- agregar_promedio_territorial(df_personas, mapa, valor_col, by = c(by_base, "cohorte"))
  todas <- agregar_promedio_territorial(df_personas, mapa, valor_col, by = by_base) |>
    dplyr::mutate(cohorte = "todas")
  dplyr::bind_rows(por, todas)
}

# ============================================================================
# Carga guardada de insumos
# ============================================================================
faltan_31 <- !all(file.exists(
  ruta_int("paes_egresados.parquet"),
  ruta_int("paes_inscripcion.parquet"),
  ruta_int("paes_rendicion_resultados.parquet"),
  ruta_int("paes_postulacion_seleccion.parquet")
))
faltan_cat <- !all(file.exists(
  ruta_int("establecimientos_chile.parquet"),
  ruta_int("sleps_chile.parquet")
))

if (faltan_cat) {
  log_msg("Faltan catalogos territoriales (corre 30_ primero).", "WARN", "32")
}
if (faltan_31 || faltan_cat) {
  log_msg("STUB: faltan parquets de 31_ (bases DEMRE) y/o catalogos -> agregacion omitida.",
          "WARN", "32")
  message("\n32_agregar_territorial.R: STUB — sin insumos completos; nada que agregar.")
} else {
  cat_estab <- arrow::read_parquet(ruta_int("establecimientos_chile.parquet"))
  cat_slep  <- arrow::read_parquet(ruta_int("sleps_chile.parquet"))
  mapa      <- mapa_territorial(cat_estab, cat_slep)

  egresados    <- arrow::read_parquet(ruta_int("paes_egresados.parquet"))
  inscripcion  <- arrow::read_parquet(ruta_int("paes_inscripcion.parquet"))
  rendicion    <- arrow::read_parquet(ruta_int("paes_rendicion_resultados.parquet"))
  postulacion  <- arrow::read_parquet(ruta_int("paes_postulacion_seleccion.parquet"))

  # ---- FOCO COBERTURA: embudo por etapa x cohorte ------------------------
  log_msg("Agregando FOCO COBERTURA (embudo x cohorte actual/anterior/todas)...", "INFO", "32")

  # Lookup id_aux+anio -> anyo_egreso. rendicion (ArchivoC) y postulacion
  # (ArchivoD) NO traen anyo_egreso; se toma de inscripcion (ArchivoB). Verificado:
  # (id_aux, anio_proceso) es 1:1 con anyo_egreso y con rbd (0 duplicados), asi
  # que el join no genera fan-out y "todas" reproduce el conteo pre-cohorte.
  egreso_lookup <- inscripcion |>
    dplyr::distinct(id_aux, anio_proceso, anyo_egreso = as.integer(.data$anyo_egreso))

  # egresados (denominador): base de la generacion; cohorte = "actual" (no existe
  # "egresado anterior": egresados_em registra a cada persona solo en su año de
  # egreso). "todas" queda == "actual" en esta etapa (sin filas anterior).
  # ALINEACION (fix F1, auditoria 20260703): la base de egreso viene indexada por
  # AGNO (año de egreso), pero las demas etapas se indexan por año del PROCESO de
  # admision. El proceso P se nutre de quienes egresaron en P-1 (anyo_egreso==P-1),
  # asi que el denominador del proceso P es la promocion de egreso agno=P-1
  # -> se coloca en anio_proceso = agno + 1L (sin esto, num>denom -> % >100% a
  # nivel comuna, donde la promocion fluctua). Corolario: el proceso mas antiguo
  # (2023, que necesitaria egreso 2022) queda sin denominador; el proceso 2026 pasa
  # a tenerlo (egreso 2025).
  etapa_egresados <- egresados |>
    dplyr::filter(.data$marca_egreso == 1) |>
    dplyr::transmute(rbd = .data$rbd, anio_proceso = as.integer(.data$agno) + 1L, cohorte = "actual") |>
    agregar_conteo_cohorte(mapa, by_base = "anio_proceso") |>
    dplyr::mutate(etapa = "egresados")

  # inscripcion: una fila de ArchivoB = un inscrito; cohorte por su anyo_egreso.
  etapa_inscripcion <- inscripcion |>
    dplyr::distinct(id_aux, rbd, anio_proceso, anyo_egreso = as.integer(.data$anyo_egreso)) |>
    dplyr::mutate(cohorte = clasificar_cohorte(.data$anyo_egreso, .data$anio_proceso)) |>
    agregar_conteo_cohorte(mapa, by_base = "anio_proceso") |>
    dplyr::mutate(etapa = "inscripcion")

  # rendicion: rindio al menos una prueba ESTE año (vigencia=="actual").
  etapa_rendicion <- rendicion |>
    dplyr::filter(.data$vigencia == "actual") |>
    dplyr::distinct(id_aux, rbd, anio_proceso) |>
    dplyr::left_join(egreso_lookup, by = c("id_aux", "anio_proceso")) |>
    dplyr::mutate(cohorte = clasificar_cohorte(.data$anyo_egreso, .data$anio_proceso)) |>
    agregar_conteo_cohorte(mapa, by_base = "anio_proceso") |>
    dplyr::mutate(etapa = "rendicion")

  # resultados validos: rindio CLEC + M1 (paquete obligatorio) este año.
  # "mate" (INV sin split) no homologa a mate1 (heredado de 31_).
  ids_obligatorias_ok <- rendicion |>
    dplyr::filter(.data$vigencia == "actual", .data$prueba %in% c("clec", "mate1")) |>
    dplyr::distinct(id_aux, anio_proceso, prueba) |>
    dplyr::summarise(n_pruebas_obligatorias = dplyr::n(), .by = c(id_aux, anio_proceso)) |>
    dplyr::filter(.data$n_pruebas_obligatorias == 2)

  etapa_resultados <- rendicion |>
    dplyr::distinct(id_aux, rbd, anio_proceso) |>
    dplyr::inner_join(ids_obligatorias_ok, by = c("id_aux", "anio_proceso")) |>
    dplyr::left_join(egreso_lookup, by = c("id_aux", "anio_proceso")) |>
    dplyr::mutate(cohorte = clasificar_cohorte(.data$anyo_egreso, .data$anio_proceso)) |>
    agregar_conteo_cohorte(mapa, by_base = "anio_proceso") |>
    dplyr::mutate(etapa = "resultados")

  # postulacion / seleccion: ArchivoD no trae rbd ni anyo_egreso -> ambos de
  # inscripcion via (id_aux, anio_proceso) (1:1 verificado).
  inscripcion_rbd <- inscripcion |>
    dplyr::distinct(id_aux, anio_proceso, rbd, anyo_egreso = as.integer(.data$anyo_egreso))

  etapa_postulacion <- postulacion |>
    dplyr::distinct(id_aux, anio_proceso) |>
    dplyr::left_join(inscripcion_rbd, by = c("id_aux", "anio_proceso")) |>
    dplyr::mutate(cohorte = clasificar_cohorte(.data$anyo_egreso, .data$anio_proceso)) |>
    agregar_conteo_cohorte(mapa, by_base = "anio_proceso") |>
    dplyr::mutate(etapa = "postulacion")

  # seleccion: estado_pref 24 o 26 (25 = lista de espera, NO cuenta).
  etapa_seleccion <- postulacion |>
    dplyr::filter(.data$estado_pref %in% c(24, 26)) |>
    dplyr::distinct(id_aux, anio_proceso) |>
    dplyr::left_join(inscripcion_rbd, by = c("id_aux", "anio_proceso")) |>
    dplyr::mutate(cohorte = clasificar_cohorte(.data$anyo_egreso, .data$anio_proceso)) |>
    agregar_conteo_cohorte(mapa, by_base = "anio_proceso") |>
    dplyr::mutate(etapa = "seleccion")

  # KPI prioridad (orden_pref==1 sobre estado_pref==24), ahora tambien por cohorte.
  # El universo estado_pref==24 coincide con el %in% c(24,26) de seleccion (ver
  # nota historica de sesion 4); el denominador se reutiliza de etapa_seleccion.
  kpi_prioridad_1 <- postulacion |>
    dplyr::filter(.data$estado_pref == 24, .data$orden_pref == 1) |>
    dplyr::distinct(id_aux, anio_proceso) |>
    dplyr::left_join(inscripcion_rbd, by = c("id_aux", "anio_proceso")) |>
    dplyr::mutate(cohorte = clasificar_cohorte(.data$anyo_egreso, .data$anio_proceso)) |>
    agregar_conteo_cohorte(mapa, by_base = "anio_proceso") |>
    # Conserva `suprimida` (fix F2): permite distinguir, tras el join, un cero
    # GENUINO (sin fila -> nadie en 1.a prioridad) de un conteo SUPRIMIDO (fila
    # con n<8 -> NA por k-anon). Sin esto, coalesce(.,0L) confunde ambos.
    dplyr::transmute(tipo_entidad, cod_entidad, anio_proceso, cohorte,
                     n_prioridad_1 = n, suprimida_p1 = suprimida)

  kpi_prioridad <- etapa_seleccion |>
    dplyr::transmute(tipo_entidad, cod_entidad, anio_proceso, cohorte,
                     n_seleccionados = n, suprimida_sel = suprimida) |>
    dplyr::left_join(kpi_prioridad_1, by = c("tipo_entidad", "cod_entidad", "anio_proceso", "cohorte")) |>
    dplyr::mutate(
      # fix F2: sin fila en kpi_prioridad_1 = cero GENUINO (nadie); fila con
      # suprimida_p1==TRUE = conteo real 1..7 resguardado -> NO se muestra como 0.
      sup_p1 = dplyr::coalesce(.data$suprimida_p1, FALSE),
      resguardo_p1 = .data$suprimida_sel | sup_p1,   # celda p1 = resguardo si sel o p1 suprimidos
      n_p1_0 = dplyr::coalesce(.data$n_prioridad_1, 0L),
      pct_prioridad_1 = dplyr::if_else(.data$resguardo_p1, NA_real_,
                                       100 * .data$n_p1_0 / .data$n_seleccionados),
      n_prioridad_1 = dplyr::if_else(.data$resguardo_p1, NA_integer_, .data$n_p1_0),
      etapa = "seleccion"
    ) |>
    dplyr::select(tipo_entidad, cod_entidad, anio_proceso, cohorte, etapa,
                 n_seleccionados, n_prioridad_1, pct_prioridad_1)

  orden_etapas <- stats::setNames(seq_along(ETAPAS_EMBUDO), names(ETAPAS_EMBUDO))
  cobertura <- dplyr::bind_rows(
    etapa_egresados, etapa_inscripcion, etapa_rendicion,
    etapa_resultados, etapa_postulacion, etapa_seleccion
  ) |>
    dplyr::mutate(orden_etapa = orden_etapas[.data$etapa]) |>
    dplyr::left_join(kpi_prioridad, by = c("tipo_entidad", "cod_entidad", "anio_proceso", "cohorte", "etapa"))

  arrow::write_parquet(cobertura, ruta_int("paes_cobertura_territorial.parquet"))
  log_msg(sprintf("OK: paes_cobertura_territorial.parquet (%d filas, %d cols).",
                  nrow(cobertura), ncol(cobertura)), "INFO", "32")

  # ---- FOCO RENDIMIENTO: puntajes por prueba x cohorte -------------------
  log_msg("Agregando FOCO RENDIMIENTO (puntajes/NEM/Ranking x cohorte)...", "INFO", "32")

  rend_coh <- rendicion |>
    dplyr::left_join(egreso_lookup, by = c("id_aux", "anio_proceso")) |>
    dplyr::mutate(cohorte = clasificar_cohorte(.data$anyo_egreso, .data$anio_proceso))

  # DIMENSION TRANSVERSAL DE DEPENDENCIA (solo focus Rendimiento; el embudo de
  # Cobertura NO se toca -> egresados/cod_depe no es homologable a
  # grupo_dependencia, ver decision de sesion 6). Mapeo oficial DEMRE:
  # 1=PP (Particular Pagado), 2=PS (Particular Subvencionado), 3 y 4=Mun.,
  # NA="sin dato" (~1,3%). grupo_dependencia es CONSTANTE por (id_aux, anio) en
  # ArchivoC (verificado), asi que entra directo al grouping sin split espurio.
  # La categoria "todas" (todas las dependencias) reproduce el agregado
  # pre-dependencia byte-identico (el territorio sigue como dimension primaria).
  dep_lbl <- function(g) dplyr::case_when(
    g == 1 ~ "PP", g == 2 ~ "PS", g %in% c(3L, 4L) ~ "Mun", TRUE ~ "sin_dato")

  # Puntajes por prueba (raw reg/inv x actual/anterior; NO publicado por 33): sin
  # corte de dependencia -> grupo_dependencia = "todas" (byte-identico al previo,
  # solo gana la columna).
  rendimiento_puntajes <- rend_coh |>
    agregar_promedio_cohorte(
      mapa, valor_col = "puntaje",
      by_base = c("anio_proceso", "prueba", "tipo_rendicion", "vigencia")
    ) |>
    dplyr::mutate(grupo_dependencia = "todas")

  # MEJOR PUNTAJE VIGENTE por prueba (ventana 4 = max sobre las 4 casillas
  # REG/INV x ACTUAL/ANTERIOR, "ultimas cuatro aplicaciones consecutivas", regla
  # oficial DEMRE "puntaje bloque"; contexto_paes.md seccion 5 + Guia de datos
  # abiertos). Se colapsa a UN mejor puntaje por persona-prueba ANTES de promediar
  # territorialmente (max entre convocatorias y entre proceso actual/anterior).
  # Excluye "mate" (INV sin split, no homologable a mate1/mate2 sin fuente, B.1).
  # NO toca el embudo (Decision 6: personas unicas, intacta). PUBLICADO -> gana el
  # corte de dependencia (PP/PS/Mun/sin_dato) ademas de "todas".
  vig_persona <- rend_coh |>
    dplyr::filter(.data$prueba %in% c("clec", "mate1", "mate2", "cien", "hcsoc")) |>
    dplyr::mutate(grupo_dependencia = dep_lbl(.data$grupo_dependencia)) |>
    dplyr::summarise(puntaje = max(.data$puntaje),
                     .by = c("id_aux", "anio_proceso", "rbd", "prueba", "cohorte", "grupo_dependencia"))
  vig_todas <- vig_persona |>
    agregar_promedio_cohorte(mapa, valor_col = "puntaje",
                             by_base = c("anio_proceso", "prueba")) |>
    dplyr::mutate(grupo_dependencia = "todas")
  vig_dep <- vig_persona |>
    agregar_promedio_cohorte(mapa, valor_col = "puntaje",
                             by_base = c("anio_proceso", "prueba", "grupo_dependencia"))
  rendimiento_vigente <- dplyr::bind_rows(vig_todas, vig_dep) |>
    dplyr::mutate(tipo_rendicion = "vigente", vigencia = "actual")

  # NEM y Ranking: atributos por PERSONA -> deduplicar por id_aux+anio antes de
  # promediar; sentinela 0 excluido. Cohorte por anyo_egreso. PUBLICADO como
  # contexto -> gana el corte de dependencia + "todas".
  personas_contexto <- rendicion |>
    dplyr::distinct(id_aux, anio_proceso, rbd, grupo_dependencia, ptje_nem, ptje_ranking) |>
    dplyr::mutate(grupo_dependencia = dep_lbl(.data$grupo_dependencia)) |>
    dplyr::left_join(egreso_lookup, by = c("id_aux", "anio_proceso")) |>
    dplyr::mutate(cohorte = clasificar_cohorte(.data$anyo_egreso, .data$anio_proceso))

  # Helper: agregado "todas" (byte-identico al previo) + corte por dependencia.
  ctx_dep <- function(valor_col, prueba_lbl) {
    base <- personas_contexto |> dplyr::filter(.data[[valor_col]] > 0)
    todas <- base |>
      agregar_promedio_cohorte(mapa, valor_col = valor_col, by_base = "anio_proceso") |>
      dplyr::mutate(grupo_dependencia = "todas")
    dep <- base |>
      agregar_promedio_cohorte(mapa, valor_col = valor_col,
                               by_base = c("anio_proceso", "grupo_dependencia"))
    dplyr::bind_rows(todas, dep) |>
      dplyr::mutate(prueba = prueba_lbl, tipo_rendicion = NA_character_, vigencia = NA_character_)
  }
  rendimiento_nem     <- ctx_dep("ptje_nem", "nem")
  rendimiento_ranking <- ctx_dep("ptje_ranking", "ranking")

  rendimiento <- dplyr::bind_rows(rendimiento_puntajes, rendimiento_vigente,
                                  rendimiento_nem, rendimiento_ranking)

  arrow::write_parquet(rendimiento, ruta_int("paes_rendimiento_territorial.parquet"))
  log_msg(sprintf("OK: paes_rendimiento_territorial.parquet (%d filas, %d cols).",
                  nrow(rendimiento), ncol(rendimiento)), "INFO", "32")

  message("\n32_agregar_territorial.R: OK. Focos agregados: cobertura, rendimiento (x cohorte)")
}
