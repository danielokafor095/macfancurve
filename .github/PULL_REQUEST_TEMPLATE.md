## Summary

<!-- Briefly describe what this pull request changes and why. -->

## Related Issues

<!-- Link related issues, e.g. Fixes #123 -->

## Checklist

- [ ] PR title follows [Conventional Commits](https://www.conventionalcommits.org/) (`feat`, `fix`, `docs`, `refactor`, `test`, `ci`, `chore`, etc.)
- [ ] `swift test` passes locally
- [ ] `./scripts/build-app.sh` builds and verifies `dist/MacFanCurve.app`
- [ ] `dist/MacFanCurve.app/Contents/MacOS/MacFanCurve --verify-menu` passes (including affected locales)
- [ ] Every modified or added `.swift` file is `<= 500` lines
- [ ] If UI strings changed, all 8 `.lproj/Localizable.strings` files are updated in lockstep and pass `plutil -lint`
