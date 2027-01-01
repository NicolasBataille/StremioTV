# StremioTV

Clients **natifs Apple** (SwiftUI + **VLCKit**) qui se connectent à **ton compte
Stremio**, récupèrent **tous tes add-ons** (dont **RealDebrid**) et lisent le
contenu directement sur l'appareil — **sans mirroring** :

- **iPhone / iPad** (`StremioTV-iOS`) : app universelle **tactile** (navigation
  adaptative onglets/barre latérale, lecteur tactile, scrubber, feuilles de
  pistes) — livrée sur **TestFlight**.
- **Apple TV** (`StremioTV`) : app **télécommande / focus** d'origine.

Le code métier (modèles, services, view-models, cœur de lecture VLC) est
**partagé** entre les deux plateformes ; seules les vues diffèrent.

> Pourquoi ce projet ? En juin 2026, Stremio a été retiré de l'App Store (iOS/tvOS)
> et l'« IPA tvOS officielle » annoncée n'est pas distribuée proprement (la page
> de téléchargement n'expose que l'Android TV, le desktop et l'iOS via AltStore PAL).
> Builder un client natif est la voie fiable pour avoir Stremio *sur l'écran* de
> l'Apple TV.

## Fonctionnalités

- **Compte Stremio** : connexion par e-mail, clé de session dans le **Keychain**, ouverture immédiate ensuite (une coupure réseau ne déconnecte pas).
- **Add-ons du compte** récupérés automatiquement (`addonCollectionGet`), y compris **RealDebrid** ; ajout manuel possible.
- **Accueil** : le titre visé remplit l'écran ; rangées « Reprendre », « Bientôt dans tes séries », puis les catalogues.
- **Films / Séries** : tous les catalogues, filtrables par genre, sans limite de page.
- **Épisodes et films à venir** : annoncés « À venir » avec leur date, partout où ils apparaissent.
- **Lecture en un geste** : la meilleure source est choisie seule (qualité, langue, taille, même version d'un épisode à l'autre) ; si elle ne répond pas, la suivante prend le relais. Le choix manuel reste possible.
- **Lecteur VLCKit** (HLS, MP4, **MKV**, AVI…) : avance cumulée ou rapide, sous-titres (intégrés et add-ons, décalage), audio, épisodes, sources, épisode suivant automatique.
- **Progression** enregistrée sur le compte, avec les règles de Stremio (`stremio-core`).
- **Bibliothèque**, **recherche** dans tous les add-ons, **mode invité** (Cinemeta), **téléchargements** sur iPhone / iPad.

### Télécommande (Apple TV)

| Touche | Dans les menus | Dans le lecteur |
|---|---|---|
| **Retour** | remonte d'un niveau ; quitte l'app depuis l'Accueil seulement | ferme ce qui est ouvert, puis la vidéo |
| **Clic** | ouvre | pause / lecture |
| **⏯** | lance la lecture (carte « Reprendre », fiche, épisode) | pause / lecture |
| **◀ ▶** | se déplacer | −10 s / +10 s, les appuis s'additionnent ; maintenus : avance rapide |
| **▲ ▼** | se déplacer | sous-titres, audio, épisodes, source |
| **Glissement** | se déplacer | déplacement précis, barre affichée ou en pause |
| **Clic long** | options du titre (retirer de « Reprendre », choisir la source) | |

## Qualité / tests

- **Tests unitaires** : décodage des réponses réelles, épisodes à venir, reprise, classement des sources, pagination, dates.
- **Tests d'interface** sur simulateur Apple TV et iPhone / iPad, dont `BackNavigationUITests` : Retour ne quitte jamais l'app depuis une page, un chargement ou le lecteur.
- `UITests/RemoteScriptUITests.swift` rejoue une suite de touches de télécommande et prend des captures (outil de mise au point).

Contrat de l'API compte vérifié à la source (`Stremio/stremio-core`) :
`POST https://api.strem.io/api/login` → `{result:{authKey,user}}` ;
`POST .../addonCollectionGet` → `{result:{addons:[{transportUrl,manifest,flags}]}}`.

## Prérequis

- macOS + **Xcode 26.5** (SDK tvOS 26.5)
- **Homebrew** + **XcodeGen** (`brew install xcodegen`)
- Runtime simulateur tvOS (`xcodebuild -downloadPlatform tvOS`) pour les tests
- Un **compte Apple Developer payant** (signature ~1 an + enregistrement de l'Apple TV)

## 1. Générer / ouvrir le projet

```bash
cd ~/Projects/StremioTV
bash scripts/fetch_vlckit.sh  # récupère TVVLCKit + MobileVLCKit (~1 Go) dans Vendor/ (une fois)
xcodegen generate             # (re)génère StremioTV.xcodeproj depuis project.yml
open StremioTV.xcodeproj
```

Deux schémas sont disponibles :

- **`StremioTV-iOS`** → iPhone / iPad (simulateur ou appareil).
- **`StremioTV`** → Apple TV (simulateur ou appareil).

```bash
# Build rapide iOS (simulateur) sans signature
xcodebuild build -scheme StremioTV-iOS \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO

# (Ré)générer l'icône iOS si besoin
python3 scripts/make_ios_icon.py
```

> **Déploiement TestFlight** (iOS + tvOS, tests internes, automatique au push
> d'un tag `v*`) : voir **[DEPLOYMENT.md](DEPLOYMENT.md)**.

> Relance `xcodegen generate` après tout ajout/suppression de fichier dans
> `Sources/`, `Tests/` ou `UITests/`.

## 2. Lancer les tests sur l'émulateur

```bash
# Créer un Apple TV simulé (une fois)
xcrun simctl create "StremioTV-ATV" \
  com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-4K \
  com.apple.CoreSimulator.SimRuntime.tvOS-26-5

# Tests unitaires + UI
xcodebuild test -project StremioTV.xcodeproj -scheme StremioTV \
  -destination 'platform=tvOS Simulator,name=StremioTV-ATV' \
  CODE_SIGNING_ALLOWED=NO
```

## 3. Déployer sur ta vraie Apple TV

1. **Appairer l'Apple TV** (même réseau) : Apple TV → *Réglages → Télécommandes et appareils → Remote App et appareils*, puis Xcode → *Window → Devices and Simulators* → **Pair** + code à l'écran.
2. Compiler, signer, installer et lancer :

   ```bash
   APPLE_TEAM_ID=XXXXXXXXXX scripts/deploy_appletv.sh "Nom de l'Apple TV"
   ```

   Si une version est déjà installée sous un autre identifiant, passe-le dans `BUNDLE_ID` : elle est mise à jour sur place et la session est conservée.
3. Au 1er lancement : *Réglages → Général → VPN et gestion des appareils* de l'Apple TV pour faire confiance au certificat.

## RealDebrid / lecture

Les add-ons **debrid** (RealDebrid via Torrentio/Comet/MediaFusion…) renvoient des
**URLs HTTPS directes**, lues par **VLCKit** — donc **HLS, MP4, MKV, AVI…** sans
distinction (là où AVPlayer échouerait sur le MKV, très fréquent). Comme ils sont
dans ta collection de compte, ils arrivent automatiquement après connexion.

Les flux **torrent purs** (`infoHash` sans `url`) ne sont pas lisibles directement :
l'app les met de côté et dit combien (il faudrait le streaming-server
`Stremio/stremio-service` sur le réseau). Avec RealDebrid, ce cas ne se présente pas.

## Architecture

```
Sources/
  Shared/                     ── code commun iOS + tvOS ──
    Models/                   Manifest, MetaItem, StreamItem, InstalledAddon,
                              LibraryItem, PlaybackRequest/Preferences, StremioAPI…
    Services/                 AddonClient, StremioAPIClient, KeychainStore,
                              AddonRepository, SessionStore, LibraryStore
    ViewModels/               Home, Search, CatalogGrid, Detail (@Observable)
    Common/                   Theme (couleurs/backdrop/langues), TrackController
    Player/
      VLCPlayerCore.swift     cœur de lecture VLC partagé (UIViewController) :
                              reprise, pistes audio/sous-titres, progression.
                              import conditionnel TVVLCKit / MobileVLCKit.
  tvOS/                       ── habillage Apple TV (focus / télécommande) ──
    StremioTVApp.swift        @main tvOS
    Views/                    Root, MainTab, Home, MetaDetail, StreamsList,
                              PlayerView (overlay + télécommande), Settings…
    Assets.xcassets           App Icon & Top Shelf (brand assets tvOS)
  iOS/                        ── habillage iPhone / iPad (tactile) ──
    StremioApp.swift          @main iOS
    Views/                    RootView, MainShell (onglets/sidebar adaptatifs),
                              HomeScreen, SearchScreen, LibraryScreen,
                              CatalogGridScreen, DetailScreen, StreamsScreen,
                              PlayerView (contrôles tactiles), TrackSelectionSheet,
                              SettingsScreen, LoginScreen, PosterComponents…
    Assets.xcassets           AppIcon (icône iOS générée)
Vendor/
  TVVLCKit.xcframework        lecteur VLC tvOS   (scripts/fetch_vlckit.sh)
  MobileVLCKit.xcframework    lecteur VLC iOS    (scripts/fetch_vlckit.sh)
Tests/                        XCTest unitaires (décodage + logique + repository)
UITests/                      XCUITest (login + parcours invité) — cible tvOS
fastlane/                     Fastfile/Appfile — livraison TestFlight (voir DEPLOYMENT.md)
.github/workflows/testflight.yml  CI : build + upload TestFlight au tag v*
scripts/fetch_vlckit.sh       récupère TVVLCKit + MobileVLCKit
scripts/make_assets.py        génère les brand assets tvOS
scripts/make_ios_icon.py      génère l'icône iOS
scripts/test_account.sh       teste le pipeline compte+RealDebrid (sortie caviardée)
```

## Limites connues

- Les épisodes marqués « vus » sur le compte sont lus, pas encore écrits. Pas de Trakt.
- Dolby Vision sans couche HDR10 : couleurs faussées par VLC 3, ces sources passent après les autres.
- Lecture torrent native non incluse (RealDebrid couvre le besoin).
- Re-signer ~1×/an (profils de dev, hors App Store).

## Licences

Protocole et `stremio-core` sous **MIT** ; cet outil personnel ne redistribue
aucun binaire Stremio. Usage personnel.
