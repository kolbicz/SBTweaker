# SBTweaker Lite (sideload)

An app-injectable subset of SBTweaker with no settings. The values are fixed:

- Fast Copy
- Fast Page Transitions: 0.01 s
- Fast Sheets: 0.01 s
- Instant keyboard show/hide: 0.01 s (the app's own animations that move
  with the keyboard, such as WhatsApp's input bar, are sped up too)

It uses Logos' internal generator, so it needs no CydiaSubstrate or ElleKit.
It only affects the app it is injected into.

## Build

```sh
make FINALPACKAGE=1
```

The output is `dist/SBTweakerLite.dylib` (arm64 + arm64e, install name
`@rpath/SBTweakerLite.dylib`). Inject it into a decrypted IPA with Sideloadly,
Feather, ESign or cyan/Azule, then sign and install as usual.

To change a value, edit `SBT_PAGE_TRANSITION_MS`, `SBT_SHEETS_MS`,
`kSBTKeyboardDuration` or `SBT_KEYBOARD_ENABLED` at the top of `Tweak.x` and rebuild.
