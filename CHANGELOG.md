# Cambios

## 0.9.5

- Lo que anuncia vídeo AV1, o solo audio DTS o TrueHD, se abre directamente con VLC. El reproductor de Apple lo
  dejaba sin imagen o sin sonido. Si también trae AAC, AC3 o DDP, se sigue abriendo con el de Apple.

## 0.9.4

- Las fuentes que dicen estar en español aparecen «sin comprobar» hasta que se mira dentro del vídeo. El botón
  «Comprobar el idioma» lee las pistas de audio de diez en diez, sin reproducirlas, y lo recuerda. Se fía de la
  etiqueta del archivo: no escucha el audio.
- Avisos de lo que puede verse mal: cortes anteriores, HDR y Dolby Vision con VLC, AV1, DTS o TrueHD con el
  reproductor de Apple, datos de acceso que VLC no envía y archivos de 25 GB o más.
- Lo comprobado manda sobre el nombre al ordenar y al elegir la mejor fuente. Lo que puede dar problemas va
  detrás de lo demás de su idioma.

## 0.9.3

- Con VLC, el tamaño de los subtítulos también cambia los que vienen dentro del vídeo. Antes solo cambiaba los de
  los addons, y los del vídeo salían mucho más grandes. No afecta a los que son imágenes ni a los que traen su
  propio diseño.
- Nuevo tamaño «Muy pequeño».

## 0.9.2

- Historial de cortes: en la pestaña Addons se ven los últimos 30, también los que se arreglaron solos.
- Subtítulos de los addons: tamaño, color y retraso. Con VLC, el retraso también vale para los del vídeo.
- La página de addons pide el código que aparece en la tele. Tras cinco fallos cambia y hay que esperar un minuto.

## 0.9.1

- Si el vídeo deja de avanzar 25 segundos sin haberlo pausado, Butaca lo reabre una vez en el mismo punto. Si
  vuelve a fallar, pregunta: reintentar, siguiente fuente o salir. Antes la imagen podía quedarse en negro sin aviso.
- El aviso muestra el estado del reproductor, la posición y el tiempo sin avanzar.
- Con VLC, el Apple TV no entra en reposo mientras el reproductor está abierto, tampoco si está cargando o en pausa.
- Las fuentes indican si son HDR o Dolby Vision. Si además se abren con VLC, van detrás de las demás de su
  idioma, porque los colores pueden verse mal (el rojo, rosa).
- Las fuentes se ordenan solo por idioma y calidad.
