.PHONY: build test fetch-model setup-cert install doctor e2e-verify package-release

build:
	./scripts/build-app.sh

test:
	swift test -c release

fetch-model:
	./scripts/fetch-model.sh

setup-cert:
	./scripts/setup-codesign-cert.sh

install: build
	./scripts/install.sh

doctor:
	swift run -c release ImoCtl doctor

e2e-verify:
	swift run -c release ImoCtl e2e-verify

package-release:
	./scripts/package-release.sh $(VERSION)
