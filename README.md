# Butaca

Cliente de addons de Stremio para Apple TV (tvOS 17 o posterior), en SwiftUI.

No aloja ni incluye vídeos. De serie trae Cinemeta y OpenSubtitles, los addons oficiales de
fichas y subtítulos; el contenido depende de los addons que añada cada persona, que debe tener derecho a verlo.

## Qué hace

- Portada con los catálogos de tus addons, géneros y paginación
- Lo último de Netflix, Apple TV+, HBO Max, Prime Video, Disney+, Movistar Plus+ y SkyShowtime en España
- Búsqueda en todos los addons
- Fichas en español con temporadas y episodios
- Reproducir abre directamente la mejor fuente; al salir del vídeo queda la lista por si se quiere otra
- Marcar como vistas películas, temporadas o episodios (manteniendo pulsado)
- Episodios nuevos del último mes de las series de Mi lista y las empezadas
- Copia de seguridad: se descarga y se restaura desde el navegador, y se acepta en el Apple TV
- Addons desde el navegador: con la app abierta, entra en `http://IP-DEL-APPLE-TV:8080`
- Al abrirse, se actualiza sola con atvloadly si hay versión nueva; también hay un botón (dirección en `Updater.swift`)
- Mi lista, Seguir viendo y reanudación (guardado solo en el Apple TV)
- Fuentes en una pestaña por addon: primero español, luego inglés y mejor calidad; oculta otros idiomas
- Comprueba qué fuentes tienen de verdad audio en español y avisa de las que pueden dar problemas
- Audio en español si lo hay; si no, subtítulos en español del vídeo o de los addons (SRT y WebVTT), y en inglés si no hay
- Tamaño, color y retraso de los subtítulos de los addons. En los del vídeo, tamaño y retraso con VLC, y tamaño y color con el de Apple
- Historial de los últimos cortes de vídeo
- Siguiente episodio automático, con cuenta atrás
- Si el vídeo se queda parado, lo reintenta una vez en el mismo punto y luego deja elegir otra fuente
- Reproductor nativo de Apple para HLS, MP4 y MOV
- Con VLC, desliza o mantén izquierda o derecha para ir a cualquier punto, y pulsa para confirmar
- VLC para MKV, AVI, WebM, WMV, FLV, TS y DASH, para DTS, TrueHD y AV1, o si falla el de Apple

## Límites

- El HDR y el Dolby Vision que se abren con VLC (casi siempre MKV) pueden verse con los colores mal.
- No reproduce torrents ni YouTube.
- Con VLC, de las cabeceras que pida un addon solo se envían User-Agent y Referer.
- La página de addons pide el código que sale en la tele, pero la conexión va sin cifrar. No abras
  el puerto 8080 en el router. Las direcciones completas no se muestran, porque pueden llevar claves.
  La copia de seguridad sí las incluye, por eso hay que aceptarla en la tele: guarda bien el archivo.
- Los textos en español son de [TMDB](https://www.themoviedb.org). Se piden a dos copias públicas de su addon de
  Stremio (`SpanishTexts.swift`), que reciben el identificador de cada título que abres. Si no responden, salen en inglés.
  Este producto usa la API de TMDB, pero no está avalado ni certificado por TMDB.
- Los estrenos por plataforma salen de la consulta que usa la web de [JustWatch](https://www.justwatch.com/es), que no
  está documentada y puede dejar de funcionar. Butaca no tiene relación con JustWatch ni con las plataformas.
- Permite conexiones HTTP sin cifrar, porque muchos addons domésticos las usan.

## Compilar

GitHub Actions compila cada cambio en `main` y, si pasa las pruebas y la app ha cambiado,
publica una [versión](https://github.com/edumu10/butaca/releases) con `Butaca-sin-firmar.ipa`.
Para instalarlo en un Apple TV hay que firmarlo con una cuenta de Apple; atvloadly puede
vigilar las versiones de este repositorio y hacerlo solo.

En un Mac: `brew install xcodegen && Scripts/vlckit.sh && xcodegen generate && open Butaca.xcodeproj`

## Licencias de terceros

Usa [VLCKit](https://code.videolan.org/videolan/VLCKit) 3.7.4, de VideoLAN, con licencia
LGPL 2.1. `Scripts/vlckit.sh` descarga el paquete oficial, sin modificar, y comprueba su SHA-256.
