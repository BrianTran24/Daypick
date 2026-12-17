.PHONY: build install-local test test-native test-sync test-updates check-live live package release

build:
	bash macos/build.sh

install-local:
	bash macos/install-local.sh

test: test-native test-sync test-updates

test-native:
	bash macos/test-native.sh

test-sync:
	bash macos/test.sh

test-updates:
	bash macos/test-updates.sh

check-live:
	xcrun swift macos/Live/Launcher.swift --check

live:
	xcrun swift macos/Live/Launcher.swift

package:
	bash macos/package.sh

release:
	bash macos/release.sh "$(VERSION)"

.PHONY: install-hooks check-staged test-hooks

install-hooks:
	python3 -B scripts/check_staged.py --install

check-staged:
	python3 -B scripts/check_staged.py

test-hooks:
	python3 -B scripts/test_check_staged.py

.PHONY: test-package
test-package:
	bash macos/test-package.sh
