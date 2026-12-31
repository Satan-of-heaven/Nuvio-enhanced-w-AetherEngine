<div align="center">

  <img src="https://nuvio.tv/assets/nuvio-app-logo-wordmark.webp" alt="Nuvio" width="320" />

  <h1>Nuvio Aether</h1>

  <p>
    An unofficial <strong>fork of a fork</strong> for iOS:<br />
    <a href="https://github.com/NuvioMedia/NuvioMobile">Nuvio Mobile</a>
    → <a href="https://github.com/luqmanfadlli/NuvioMobile-Enhanced">Nuvio Enhanced</a>
    → <strong>Nuvio Aether</strong> (this repo)
  </p>

  <p>
    Swaps <code>MPVKit</code> for <strong>AetherEngine</strong> on iOS for native E-AC-3 Dolby Atmos / Spatial Audio,
    Dolby Vision Profiles 5/7/8, and VideoToolbox hardware decode — installable side by side with regular Nuvio Enhanced.
  </p>

  <p>
    <a href="https://github.com/Satan-of-heaven/Nuvio-enhanced-w-AetherEngine/releases/latest">Releases</a> ·
    <a href="https://github.com/Satan-of-heaven/Nuvio-enhanced-w-AetherEngine/raw/refs/heads/enhanced/store.json">SideStore Source</a> ·
    <a href="https://github.com/luqmanfadlli/NuvioMobile-Enhanced">Parent fork</a> ·
    <a href="https://github.com/NuvioMedia/NuvioMobile">Original upstream</a> ·
    <a href="https://nuvio.tv">nuvio.tv</a>
  </p>

</div>

> **Unofficial fork of a fork.** Not affiliated with or supported by the Nuvio team or Nuvio Enhanced.
> - AetherEngine / Nuvio Aether bugs → report **here**.
> - General Enhanced features & Android bugs → report on [NuvioMobile-Enhanced](https://github.com/luqmanfadlli/NuvioMobile-Enhanced/issues).
> - Core Nuvio bugs reproducible on official builds → report on [NuvioMobile](https://github.com/NuvioMedia/NuvioMobile/issues).

---

## Install

### iOS — SideStore / AltStore

Add this source URL to install **Nuvio Aether**:

```
https://github.com/Satan-of-heaven/Nuvio-enhanced-w-AetherEngine/raw/refs/heads/enhanced/store.json
```

Or download the unsigned IPA from the [latest release](https://github.com/Satan-of-heaven/Nuvio-enhanced-w-AetherEngine/releases/latest).

- **Requires iOS 17.4+** (AetherEngine platform floor).
- **Side-by-side install:** uses bundle ID `com.nuvio.aether` (widget `com.nuvio.aether.DownloadsWidgetExtension`), so it installs alongside regular **Nuvio Enhanced** (`com.nuvio.media`).
- **In-app updates:** pinned strictly to this repository and defaults to the **Beta** channel on fresh installs.

### Android & standard iOS builds

This fork only builds iOS IPAs with AetherEngine. For Android APKs or standard `MPVKit` iOS builds, use the parent fork: [luqmanfadlli/NuvioMobile-Enhanced](https://github.com/luqmanfadlli/NuvioMobile-Enhanced/releases).

---

## What this fork changes

Everything from Nuvio Mobile and Nuvio Enhanced stays intact (see [what Enhanced adds](https://github.com/luqmanfadlli/NuvioMobile-Enhanced#what-enhanced-adds) and [Enhanced releases](https://github.com/luqmanfadlli/NuvioMobile-Enhanced/releases) for the full upstream changelog).

### Added in Nuvio Aether
- **AetherEngine 8.x (`>= 8.0.0`) + FFmpegBuild-SPM (`>= 4.5.0`):** replaces `MPVKit` on iOS for native E-AC-3 Dolby Atmos / multichannel Spatial Audio, Dolby Vision Profiles 5/7/8, HDR10+, and VideoToolbox hardware decode.
- **iOS playback hook parity:** seek-bar thumbnails (with HLS fallback and low-memory cache flushing), AudioSync spot decoder, Anime4K Metal line-art upscaling (iOS 26+ devices), GPU deinterlace/decomb, `libass`-style subtitle overlay with Hebrew RTL fix and CoreText PiP subtitle burn-in, Night Mode + 0–200% volume boost (preserving Atmos passthrough when volume ≤ 100% and Night Mode is off), multi-key ClearKey, and immediate audio language switching.
- **Trakt PKCE / device-code sign-in:** secret-less device-code auth on `auth.trakt.tv` so connecting Trakt works without colliding with `nuvio://` on Nuvio Enhanced.
- **Fork isolation & auto-sync:** `com.nuvio.aether` identity, fork-only in-app updater (defaults to Beta), and a 6-hour GitHub Actions workflow tracking both `luqmanfadlli/NuvioMobile-Enhanced:enhanced` and `superuser404notfound/AetherEngine` releases.

### Known limitations
- **iOS 17.4+** minimum.
- **No 24→60 frame interpolation** (motion smoothing maps to GPU deinterlace/decomb instead).
- **Anime4K Metal line-art** requires iOS 26+ on a real device (SDR only).
- **No split external `audioUrl`**, and no `mpv` deband or brightness/contrast/saturation/gamma filters.
- **No official Nuvio account sign-in** (upstream Supabase credentials aren't in this fork); use **Trakt** or **SIMKL** for Continue Watching sync.

---

## Build from source

Requires macOS and Xcode (iOS 17.4+ deployment target).

```bash
git clone https://github.com/Satan-of-heaven/Nuvio-enhanced-w-AetherEngine.git
cd Nuvio-enhanced-w-AetherEngine
git checkout enhanced
./scripts/prepare-ios-dependencies.sh
./scripts/build-ios-ipa.sh
```

### Staying in sync

This fork tracks `luqmanfadlli/NuvioMobile-Enhanced` (`enhanced`) and `superuser404notfound/AetherEngine` releases automatically every 6 hours via [`.github/workflows/sync-upstream-and-release.yml`](.github/workflows/sync-upstream-and-release.yml).

---

## Credits

- [NuvioMedia/NuvioMobile](https://github.com/NuvioMedia/NuvioMobile) — original Nuvio app ([support upstream](https://nuvio.tv/support)).
- [luqmanfadlli/NuvioMobile-Enhanced](https://github.com/luqmanfadlli/NuvioMobile-Enhanced) — parent fork (UI, Smart Streams, Live TV, SportsHub, downloads, and more).
- [superuser404notfound/AetherEngine](https://github.com/superuser404notfound/AetherEngine) (LGPL-3.0 + Apple Store/DRM Exception) and [FFmpegBuild-SPM](https://github.com/superuser404notfound/FFmpegBuild-SPM) / [FFmpegBuild](https://github.com/superuser404notfound/FFmpegBuild) (LGPL-2.1) — iOS playback engine.
- [homelessbrian/NuvioPlusIPTV-Mobile](https://github.com/homelessbrian/NuvioPlusIPTV-Mobile) (GPL-3.0) — SportsHub and channel groups inspiration.

## License

[GNU General Public License v3.0](./LICENSE) — same as upstream.
