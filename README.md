# StremioTV

Clients **natifs Apple** (SwiftUI + **VLCKit**) qui se connectent à **ton compte
Stremio**, récupèrent **tous tes add-ons** (dont **RealDebrid**) et lisent le
contenu directement sur l'appareil — **sans mirroring** :

- **iPhone / iPad** (`StremioTV-iOS`) : app universelle **tactile** (navigation
  adaptative onglets/barre latérale, lecteur tactile, scrubber, feuilles de
  pistes) — livrée sur **TestFlight**.
- **Apple TV** (`StremioTV`) : app **télécommande / focus** d'origine.

Le code métier (modèles, services, view-models, cœur de lecture) est
**partagé** entre les deux plateformes ; seules les vues diffèrent.

> Pourquoi ce projet ? En juin 2026, Stremio a été retiré de l'App Store (iOS/tvOS)
> et l'« IPA tvOS officielle » annoncée n'est pas distribuée proprement (la page
> de téléchargement n'expose que l'Android TV, le desktop et l'iOS via AltStore PAL).
> Builder un client natif est la voie fiable pour avoir Stremio *sur l'écran* de
> l'Apple TV.

## Fonctionnalités

- **Compte Stremio** : connexion par e-mail, ou en scannant un QR code sur la télé ; clé de session dans le **Keychain**, ouverture immédiate ensuite (une coupure réseau ne déconnecte pas).
- **Add-ons du compte** récupérés automatiquement (`addonCollectionGet`), y compris **RealDebrid** ; ajout manuel possible.
- **Accueil** : le titre visé remplit l'écran ; rangées « Reprendre », « Bientôt dans tes séries », puis les catalogues.
- **Films / Séries** : tous les catalogues, filtrables par genre, sans limite de page.
- **Épisodes et films à venir** : annoncés « À venir » avec leur date, partout où ils apparaissent.
- **Lecture en un geste** : la meilleure source est choisie seule (qualité, langue, taille, même version d'un épisode à l'autre) ; si elle ne répond pas, la suivante prend le relais. Le choix manuel reste possible.
- **Lecteur VLCKit** (HLS, MP4, **MKV**, AVI…) : avance cumulée ou rapide, sous-titres (intégrés et add-ons, décalage), audio, épisodes, sources, épisode suivant automatique.
- **HDR et Dolby Vision** : ces vidéos passent par le lecteur d'Apple, MKV compris, avec leurs vraies couleurs et le son Atmos. La télé change de mode si « Adapter au contenu » est activé sur l'Apple TV.
- **Progression** enregistrée sur le compte, avec les règles de Stremio (`stremio-core`). Sans réseau, elle est gardée sur l'appareil et envoyée au retour.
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
distinction (là où AVPlayer échouerait sur le MKV, très fréquent). Les vidéos HDR
et Dolby Vision, que VLC ne sait pas afficher comme telles, sont réemballées au
vol pour AVPlayer, sans conversion. Comme ils sont
dans ta collection de compte, ils arrivent automatiquement après connexion.

Les flux **torrent purs** (`infoHash` sans `url`) ne sont pas lisibles directement :
l'app les met de côté et dit combien (il faudrait le streaming-server
`Stremio/stremio-service` sur le réseau). Avec RealDebrid, ce cas ne se présente pas.

## Architecture

```
Sources/
  Shared/                     ── code commun iOS + tvOS ──
    Models/                   réponses des add-ons et du compte, SeriesGuide (où
                              en est une série : à voir, vu, à venir), ReleaseLabel
                              (dates), LibraryItem (règles de progression)
    Services/                 AddonClient, StremioAPIClient, KeychainStore,
                              AddonRepository, SessionStore, LibraryStore,
                              téléchargements (Download…)
    Playback/                 StreamResolver (interroge les add-ons), StreamRanking
                              (classe les sources), PlaybackSession (une séance :
                              source, repli, épisode suivant, progression)
    Player/PlayerCore         cœur de lecture : choix du moteur, reprise, pannes
    Player/VLCEngine          moteur VLC (TVVLCKit / MobileVLCKit)
    Player/Native/            moteur d'Apple pour le HDR et le Dolby Vision :
                              lecture du MKV par morceaux, réemballage en MP4
                              servi en local, sous-titres
    ViewModels/               Home, CatalogGrid, Detail, Search (@Observable)
    Design/                   couleurs, typographie, images et logos
  tvOS/                       ── Apple TV (focus / télécommande) ──
    Views/                    Root, MainTab, Home, Catalog, Detail, Sources,
                              Library, Search, Settings, Login
    Player/                   PlayerScreen (attente, échec), PlayerSurface
                              (télécommande), PlayerOverlay (commandes, panneaux)
    Components/               Spotlight (titre visé), Tiles, Styles
  iOS/                        ── iPhone / iPad (tactile) ──
    Navigation/ Views/ Player/ Components/
Vendor/                       TVVLCKit et MobileVLCKit (scripts/fetch_vlckit.sh)
Tests/                        tests unitaires
UITests/, UITests-iOS/        tests d'interface Apple TV, iPhone / iPad
fastlane/, .github/workflows/ livraison TestFlight (voir DEPLOYMENT.md)
scripts/                      deploy_appletv.sh, fetch_vlckit.sh, icônes,
                              test_account.sh (compte + RealDebrid, sortie caviardée)
```

La progression n'est jamais écrite à partir d'une copie ancienne : `LibraryStore`
rejoue chaque changement sur la version du compte, et n'envoie rien s'il n'a pas
pu la lire. Les autres apps Stremio partagent ces données.

## Limites connues

- Pas de Trakt.
- Blu-ray en Dolby Vision (profil 7) : lus en HDR10, l'Apple TV ne connaît pas ce profil.
- HDR dont la langue voulue n'existe qu'en DTS ou TrueHD, ou fichier sans index : lus par VLC, sans passer la télé en HDR.
- Lecture torrent native non incluse (RealDebrid couvre le besoin).
- Re-signer ~1×/an (profils de dev, hors App Store).

## Licences

Protocole et `stremio-core` sous **MIT** ; cet outil personnel ne redistribue
aucun binaire Stremio. Usage personnel.
