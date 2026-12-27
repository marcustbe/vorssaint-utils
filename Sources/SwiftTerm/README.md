# SwiftTerm (vendored)

Terminal emulator behind Vorssaint's Terminal tool. MIT licensed, see `LICENSE`.

- Source: https://github.com/migueldeicaza/SwiftTerm at commit `eae41223fb45ceb12394b362352d269deef6684f` (2026-11-04), `Sources/SwiftTerm` without the iOS and DocC folders.
- `Generated/` holds what the package's build plugin would write (`SwiftTermBuildInfoGenerator` run once on that checkout).
- `build.sh` compiles it into its own module (`build/objects/SwiftTerm/libSwiftTerm.a`) and only rebuilds it when a file here changes.
- To update: copy the new `Sources/SwiftTerm` over this folder (keep `Generated/`, `LICENSE`, this file), rerun the generator, then build.
