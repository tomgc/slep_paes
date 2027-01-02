# Decisión: sin mínimo de casos para mostrar un resultado

- **Fecha:** 2026-12-29 (aplicada el 2027-01-01)
- **Estado:** vigente
- **Decisión tomada por:** el titular
- **Alcance:** `10_utils/10_configuracion.R`, `30_procesamiento/33_motor_template.html`
  y el sitio publicado (`docs/index.html`)

## Decisión

No hay un mínimo de casos para mostrar un resultado, aunque sea de una sola persona.

## Motivo

Los datos de este proyecto son públicos: cualquiera los puede bajar del DEMRE y del
MINEDUC.

## Qué cambia

- `UMBRAL_SUPRESION_CELDA` pasa de 8 a 1. Con ese valor, `aplicar_supresion()`
  (`32_agregar_territorial.R`) no oculta ninguna celda y el cero sigue siendo cero.
- El sitio y sus descargas ya no dicen «resguardo». Donde no hay ninguna persona en
  el grupo dicen «Sin dato».
- La ficha de fuentes del sitio explica que se muestran todos los grupos y que el
  DEMRE ya omite o agrupa registros con menos de 8 casos en los datos que publica.

## Qué implica

- En un grupo de una sola persona, la media publicada es su puntaje.
- Lo que el DEMRE omite o agrupa en origen no se puede recuperar desde aquí.
- Siguen sin publicarse las bases por persona, los identificadores (`ID_aux`, `MRUN`),
  la fecha de nacimiento y los resultados por establecimiento.

## Qué reemplaza

- La fila «Supresión de celdas chicas» y la mención a `UMBRAL_SUPRESION_CELDA` de
  `20260630_decision_patron_comun_y_paleta.md`.
- El umbral de 8 citado en `20260702_decision_camino_a_motor_33.md`.

Esos documentos no se editan: registran lo que regía en su fecha. Los scripts de
`andamios/auditoria_datos_pre_push/` verifican el umbral de 8 y se detienen con el
valor nuevo; quedan como registro de la auditoría de 2026-07.

## Cómo se revierte

Volver `UMBRAL_SUPRESION_CELDA` a `8L`, restaurar los textos del template y correr
`run_all(from = 32)`. Lo ya publicado queda en el historial de Git.
