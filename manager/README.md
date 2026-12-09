# Configuration utility for libhooker (iOS 12 and higher)

## Languages / Toolkits

This is primarily written in Swift and uses ~~SwiftUI~~ UIKit for its interface

RIP SwiftUI for being buggy :( -- we tried

## Credits

* libhooker is written by CoolStar
* Thanks to Morpheus_____ for documenting launchd
* Contains code from Anemone's configuration utility
* Contains a lightweight version of Sileo's backend

* License

Licensed under a modified BSD license for use on the Procursus bootstrap. See: [LICENSE](LICENSE).

This product includes software developed by CoolStar.

## Optional RootHide Procursus addon

This adaptation of `coolstar/libhooker-configurator` (upstream main at `167560fe`)
provides process and per-tweak configuration for the RootHide libhooker engine.
The optional package requires `roothide`, iOS 15 or newer, and
`org.coolstar.libhooker (>= 1.6.9-36)`. Engine 22 does not implement this
configuration contract. The upstream [Makefile](Makefile) remains the rootful
build; [build-roothide.mk](build-roothide.mk) is a separate addon entry point.

The RootHide interface includes the global Tweaks and webpage switches, default
process policy, SpringBoard, applications, and daemons. It hides the old ABI and
memory-backend compatibility controls. Application discovery still uses
LaunchServices. Daemons are discovered from `/System/Library/LaunchDaemons` and
`jbroot("/Library/LaunchDaemons")`, using `Program` or the first
`ProgramArguments` item. The list includes installed services even when stopped;
services with the same executable share one configuration. Directory failures,
unreadable plists, and missing lists are reported in the interface. Relative
executable paths cannot be configured and are counted as skipped.

Settings save as they are edited. Opening the app or a configuration screen only
reads preferences and registers in-memory defaults. The Global Tweaks switch
writes a preference and needs no setuid helper. RootHide uses no helper or app
commands for respring, ldrestart, or userspace reboot. Restart the target app or
respring SpringBoard to apply changes. Use Dopamine for a userspace reboot. Running processes do not reload these settings live.

### Changes in 1.5.9

- `CapsuleSegmentedControl` is now drawn entirely by the app (a `UIControl` subclass) instead of re-styling `UISegmentedControl`'s private subviews. In 1.5.8 only the outline became a capsule on devices: the system thumb's small rounded rectangle and shadow are baked into a stretchable image inside a padded image view, so clipping that view's layer did not change the visible shape, and UIKit resets it during its own layout and slide animations.
- The new control: a capsule track in the system tertiary fill (light/dark adaptive), and a capsule thumb inset 2 pt (white in light mode, system grey 4 in dark mode) with a soft system-style shadow and hairline. Selection slides with a spring (0.3 s, damping 0.85; a short fade with Reduce Motion), the selected title is semibold and the others regular, all following Dynamic Type. Tap a segment or press and drag the thumb across segments like the system control; the thumb shrinks slightly while held. `.valueChanged` is sent only when the user changes the selection (programmatic `selectedSegmentIndex` changes animate but send nothing), with a selection haptic from the control itself.
- Same interface as before (`init(items:)`, `selectedSegmentIndex`, `insertSegment`/`removeAllSegments`/`setTitle`, `.valueChanged` targets). Used by the Customized/All list control and the Allow/Deny row, both 36 pt high; the same code runs on iOS 12 through 18.
- VoiceOver: each segment is a button element, the selected one carries the Selected trait.

### Changes in 1.5.8

- Switches and segmented controls animate natively again. The app page no longer calls `reloadData()` on every edit and now reuses registered cells (callbacks are cleared in `prepareForReuse`); toggling Enable Tweaks or Custom Tweak Selection inserts/removes sections and rows with a fade and re-applies the group corners; visible switches, icons, the selected count and the footer update in place. The home tiles only cross-fade the hero status chip instead of reloading rows. Programmatic changes and failed-save rollbacks use `setOn(_:animated: true)` and never override a switch being dragged. Saving logic is unchanged.
- App pages open with the settings already in memory instead of dimming every time; background refreshes no longer dim or block editing. Rows that push keep their selection and fade it out with the back transition (restored if the swipe is cancelled); lists refresh in `viewDidAppear`, not mid-swipe.
- Capsule segmented controls: the Customized/All control (36 pt, 12/12 pt spacing) and the Allow/Deny control share one `CapsuleSegmentedControl` (capsule outline; the capsule thumb did not take effect on devices, fixed in 1.5.9). The Allow/Deny row is symmetric and self-sizing. The search field is a capsule too.
- Consistency pass with one set of design constants (`LH`): 18 pt cards and groups, 22 pt hero, icon corners 0.225 × side (29/36/64/84 pt), 12/16 pt spacing, unified chips (4/10 insets, 14% tint, darker red text in light mode), system disclosure arrows on every list row with the status chip inside the row, squircle app icons, regular-weight row titles, Dynamic Type on every switch row, no shrinking of long tweak names, brand colour in Tweak Compatibility. Switches stay system green.
- Tweak rows: selected tweaks show the brand-purple icon, unselected ones a grey icon (the colour was previously ignored). Leading spaces in file names are ignored for display and sorting (keys stay unchanged). Allow mode with nothing selected shows an orange note that the process will load no tweaks.
- Interaction polish: shared, prepared haptics (also on the non-RootHide Tweaks/Old ABI switches, compatibility choice, reset and inherit), cross-fade when switching list segments and when app icons load, press feedback on the home toggle tiles, a navigation bar whose appearance is set once (the background fades through its own view, so the title no longer flickers on push/pop), reloads only when the text size changes.
- Accessibility and edge cases: switch rows read as one element, list rows read their status, the hero card reads as one sentence; tiles stack vertically at accessibility text sizes; long app names no longer push into the bar button; the empty state moves up on short screens; Tweak Compatibility reports save failures; the list no longer re-reads the configuration for every row.
- The home Apply button is replaced by a Credits button (person.2.circle): a themed card listing CoolStar (original libhooker author) and Doimty (Configurator port and maintenance) with links to their GitHub pages and the app version. RootHide builds drop the "settings are saved" Apply alert; non-RootHide builds keep Apply (respring/userspace reboot) and show Credits on the left.

### Changes in 1.5.7

- Fixes for the 1.5.6 redesign: transparent home navigation bar that fades in with the small title on iOS 13-15, self-sizing app header, live Dynamic Type, capsule and gradient layout fixes, no cell reuse leftovers, cards aligned with the groups.
- The Customized/All list choice is remembered (first visit shows All); customized rows keep the disclosure arrow; app pages fade in a small title when scrolled; toggle tiles are tappable as a whole and read as one switch in VoiceOver.

### Changes in 1.5.6

- Redesign: gradient hero with the libhooker icon, two toggle tiles, brand-purple squircle icons, capsule status chips, segmented Customized/All lists with per-row status, centered app header, Dynamic Type fonts, no duplicate large title on the home page.

### Changes in 1.5.5

- Full "Native Pro" redesign: home status card (version, injection state, jailbreak and iOS), 18 pt rounded groups, semantic system colours, process rows show customized counts, app list with real app icons and a Customized section, app page header with icon and mode badge, tweak rows with icons and a selected count, empty and no-result states, haptic feedback on switches.

### Changes in 1.5.4

- Redesign step 1 (Native Pro direction): indigo accent colour app-wide; Settings-style coloured rounded-square SF Symbol icons on the home screen rows (Tweaks, web tweaks, defaults, reset, SpringBoard, Applications, Daemons). iOS 13+ only; older systems show no icons.

### Changes in 1.5.3

- A refresh requested while another refresh is running now actually reruns (it was swallowed by the two-second throttle, leaving the list stale and the pull-to-refresh spinner running).
- Removed the unused SwiftUI `TweakCompatibility.swift` (not part of the Xcode target).

### Changes in 1.5.2

- The jailbreak row reads Dopamine RootHide's own version from `jbroot/basebin/.version` and `.version-roothide` (for example 3.0.13-30) instead of the libroothide package version (0.1.0); other RootHide environments show RootHide.
- Package maintainer and author list Doimty as the roothide port maintainer; icon and depiction point to doimty.github.io. No code changes.

### Changes in 1.5.1

- Package name is plain `libhooker Configurator`; no code changes from 1.5.

### Changes in 1.5 (formerly 1.4+roothide.2)

- Package versions and tweak-directory scans load off the main thread; getters do not start repeated I/O. Package refreshes coalesce, keep the last good snapshot on read failure, and update the visible rows on completion.
- Opening the app registers defaults without reading or writing the preference file. Screens explicitly read a snapshot in the background and keep editing disabled until that read completes. Returning to a screen, foreground activation and pull-to-refresh reload external changes.
- A delayed read started before a save is discarded using a generation check. Single-process saves and inheritance deletion apply to the latest on-disk configuration tree, preserving other processes edited externally. Atomic mode/flush/rename and failed-edit rollback remain unchanged. Individual saves remain synchronous; no write durability was traded for speed.
- Process list errors include at most five concrete details plus a total count. Hidden apps remain filtered; relative daemon executable paths remain unconfigured rather than guessed. Deterministic plist ordering stabilizes shared-executable labels.
- The app declares arm64 capabilities. No new engine toggles, helpers, restart commands, or device actions are introduced.

### Build on macOS

Use Xcode with its command-line tools, `ldid`, `dpkg-deb`, and the pinned RootHide
Theos checkout `88506b2` including its submodules. The UIKit app uses the selected
Xcode's platform iPhoneOS SDK with deployment target 15.0; it does not use the
patched SDK intended for Theos engine builds. The build does not download tools,
sign with Apple credentials, install packages, or operate a device.

```sh
export THEOS=/absolute/path/to/roothide-theos
export LHC_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
bash tests/run.sh
make -f build-roothide.mk package
```

When the parent repository vendors this checkout under `manager/`, use:

```sh
bash manager/tests/run.sh
make -C manager -f build-roothide.mk package
```

The script passes `LHC_ROOTHIDE` to both Swift and Objective-C, deployment target
15.0 and `ARCHS=arm64` to `xcodebuild`. It includes `$THEOS/vendor/include` and
`$THEOS/include` and links `-lroothide` from
`$THEOS/vendor/lib/iphone/roothide`. That library's RootHide install name is
resolved through the app's `.jbroot` link supplied by the RootHide installer.
The C/Objective-C bridge stays in the existing CoreServices source known to the
Xcode project. It calls the actual `jbroot` / `rootfs` APIs from
`<roothide/roothide.h>`; it does not scan for randomized roots.

Default outputs:

- App: `.build/roothide/Build/Products/Release-iphoneos/libhooker.app`.
- Package: `packages/org.coolstar.libhooker-configurator_1.5.9_iphoneos-arm64e.deb`.
- Package app payload: `/Applications/libhooker.app`, signed by `ldid` with
  [Entitlements-roothide.plist](Entitlements-roothide.plist). `IsTweakManager` is
  set on the packaged app. No helper, setuid file, or maintainer script is added.
- License and credits: `/usr/share/doc/org.coolstar.libhooker-configurator/copyright`
  and `README.md` inside the package.

`LHC_BUILD_DIR`, `LHC_OUTPUT_DIR`, `LHC_PACKAGE_VERSION`, and `LHC_SDK` may be set
for CI. The package architecture is `iphoneos-arm64e`, while the UIKit executable
uses stable arm64 code. The default source Bundle ID is
`org.coolstar.libhooker-configurator`; changing it does not move engine settings.
The parent repository builds and uploads artifacts only; it does not retain the upstream external repository uploader.

### Preference contract with engine 23

The fixed device path is
`jbroot("/var/mobile/Library/Preferences/org.coolstar.libhooker.plist")`, independent
of the app Bundle ID. The simulator uses an Application Support file instead.
Writes serialize a binary plist to a unique temporary file beside the target,
set mode `0644`, flush it, then atomically rename it over the target. Registration
is never persisted by itself. Saves preserve unrelated top-level keys from the
latest on-disk file. Read, serialization, permission, and rename failures are
visible; a failed edit reverts and leaves the previous file intact. An invalid
existing plist is never silently replaced.

The engine contract has top-level `tweaksEnabled` and `webProcessTweaks` booleans,
both defaulting to `true`, plus `tweakconfigs` with `default`, `bundles`, and
`paths` records. One whole process record wins in this order:

1. Matching application Bundle ID.
2. Matching logical executable path, even when there is a Bundle ID but no
   matching bundle record.
3. The `default` record.
4. Built-in field defaults when there is no record or a field is absent.

Fields are not merged from lower-priority records. A record contains
`enableTweaks` (default `true`), `customConfig` (default `false`), `allowDeny`
(default `1`), and `tweakConfigs` (a dictionary of exact `*.dylib` filenames to
selection booleans). With `customConfig=false`, only a tweak's existing Filter
applies. With `customConfig=true`, **Allow (0)** permits only selected tweaks and
**Deny (1)** blocks selected tweaks. Those restrictions never bypass a tweak's
Filter. Disabling a process, the global switch, or the webpage gate skips the
applicable injection before list selection. Any engine `IsTweakManager`
exception applies only to per-tweak restrictions.

Executable keys use `rootfs()` and remove its exact `/rootfs/` prefix for system
paths. Physical randomized bootstrap paths are not persisted. Application rows
retain their logical executable path for fallback lookup; daemon rows are keyed
by their logical executable. **Inherit** deletes the specific bundle or path
record, preserving the default and allowing the next matching record to apply.
Saved filenames for temporarily uninstalled tweaks remain editable and are
preserved by later saves.

### Validation and remaining limits

[tests/main.swift](tests/main.swift) compiles the real Foundation preference and
path code without UIKit. Its 18 tests cover deferred and coalesced reads, main-queue completion, stale-read rejection, failure/retry, per-process merge/reset, no writes on open or registration,
mode `0644`, atomic failure preservation and cleanup, malformed and
non-dictionary plists, serialization errors, independent top-level edits,
current path resolution at save, whole-record precedence, inheritance removal,
and exact filename / Allow-Deny round trips. The native RootHide bridge needs the
iOS build and RootHide runtime; the standalone tests exercise the logical path
normalization after that API returns.

[tests/check_contract.py](tests/check_contract.py) is a portable static check for
the fixed domain, RootHide build branches, absence of legacy helpers / IPC /
network calls in those branches, package metadata, plist syntax, localization
coverage, and a single compiled localization helper. Both copies of the
upstream localization helper remain on disk; only the existing Contrib copy is
referenced by the Xcode Sources build phase, so no duplicate-file refactor is
needed.

```sh
python3 tests/check_contract.py
bash -n scripts/build-roothide.sh tests/run.sh
git diff --check
```

The implementation host is Windows and has no Xcode, iOS SDK compiler, or Swift
compiler. Portable static and shell-syntax checks were run locally; native
Foundation tests and the UIKit build must pass in the parent's macOS CI. No
installation or test on the iPhone14,3 / iOS 15.1.1 device has been performed.
App registration, `.jbroot` linking, readable daemon access, and actual injection
behavior remain device integration checks for the RootHide installer and engine.

