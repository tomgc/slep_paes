# Reporte: sin mínimo de casos (2027-01-01)

**Estado:** publicado el 2027-01-01 con el commit `dffe064` (el cambio del sitio es
`37c779b`). La página en línea es igual a `docs/index.html`. La publicación se detuvo
primero porque cambiaba una cifra que ya se veía (ver «Lo que detuvo la publicación»);
el titular aprobó publicar con las sumas por región completas.

## Línea base

`run_all(from = 32)` antes de los cambios reprodujo la versión publicada: mismas
llaves y ninguna cifra distinta en cobertura (25.131 filas) ni en rendimiento (92.573).

## Resultado con el mínimo en 1

| | Cobertura | Rendimiento |
|---|---|---|
| Filas (sin cambio) | 25.131 | 92.573 |
| Filas ocultas antes → ahora | 963 → 0 | 4.534 → 0 |
| De las que aparecen, con una sola persona | 97 | 523 |
| Cifras guardadas ya visibles que cambiaron | 0 | 0 |

- Porcentajes de primera prioridad ocultos en filas a la vista: 354 → 0.
- Porcentajes por territorio que calcula la página (comuna, SLEP, región y país, todos
  los años y cohortes): 21.804 iguales, 0 distintos, 951 nuevos.

## Lo que detuvo la publicación

En una región, la página permite excluir comunas y vuelve a sumar las que quedan. Esa
suma omitía las comunas ocultas, sin avisarlo. Ahora las incluye, y por eso cambia.
Medido excluyendo una comuna a la vez, en las 16 regiones:

- Cobertura: cambian 8.709 de 21.872 sumas. La diferencia mediana es de 8 personas y la
  máxima de 43 (Los Lagos, 2023, cohortes anteriores, seleccionados: de 2.259 a 2.302).
- Rendimiento, todas las dependencias: cambian 11.790 combinaciones en su número de
  casos. La media se mueve 0,08 puntos en la mediana y 13,1 como máximo (Magallanes,
  2023, cohortes anteriores, Matemática 2).

Es efecto directo de mostrar todos los grupos: la suma anterior estaba incompleta. Sin
comunas excluidas, ninguna cifra cambia.

## Comprobación en navegador

Chrome sin ventana, sobre `docs/index.html`: carga sin errores. Se recorrieron 9.942
vistas y 14.562 hojas de descarga: «resguardo» no aparece en ninguna, y tampoco valores
rotos.

## Decisiones tomadas en el camino

- En la suma de una región con comunas excluidas, cero personas en primera prioridad se
  guarda como 0 y no como vacío. Con grupos pequeños a la vista, el vacío habría dejado
  la tarjeta en blanco.
- Se quitó `supBox()` del template: nadie la usaba y su único texto propio era la leyenda.
- Se corrigieron además dos menciones al umbral en `contexto_paes.md` y los comentarios
  de `32_agregar_territorial.R`.
- «Sin dato» también aparece en «Retención por comuna» con las cohortes «Anteriores» y
  «Todas», porque ahí no hay cifra de egresados que sirva de base. Antes decía «resguardo».

## Pendiente

- La suite de `50_documentacion/suite/` todavía dice que se ocultan los grupos de menos
  de 8 personas. No estaba en lo pedido y no se tocó. Regenerarla requiere el paquete
  `suitedoc`, que no está instalado en esta máquina.
