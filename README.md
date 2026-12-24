# Butaca

Cliente de addons de Stremio para Apple TV (tvOS 17 o posterior), en SwiftUI.

No aloja ni incluye vídeos. De serie solo trae Cinemeta, el addon oficial de fichas; el
contenido depende de los addons que añada cada persona, que debe tener derecho a verlo.

## Qué hace

- Portada con los catálogos de tus addons, géneros y paginación
- Búsqueda en todos los addons
- Fichas con temporadas y episodios
- Mi lista, Seguir viendo y reanudación (guardado solo en el Apple TV)
- Reproductor nativo de Apple

## Límites

- Reproduce lo que admite AVPlayer: HLS, MP4 y MOV. No MKV, torrents ni YouTube.
- Aún no carga subtítulos externos de addons, solo los incluidos en el vídeo.
- Permite conexiones HTTP sin cifrar, porque muchos addons domésticos las usan.
- Todavía no tiene icono, necesario para publicar en la App Store.

## Compilar

GitHub Actions compila cada cambio en `main`. En la pestaña **Actions**, el artefacto
`Butaca` contiene una captura y `Butaca-sin-firmar.ipa`. Para instalarlo en un Apple TV
hay que firmarlo con una cuenta de Apple.

En un Mac: `brew install xcodegen && xcodegen generate && open Butaca.xcodeproj`
