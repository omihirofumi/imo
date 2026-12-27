.PHONY: build test fetch-model install doctor e2e-verify

build:
	./scripts/build-app.sh

test:
	swift test -c release

fetch-model:
	./scripts/fetch-model.sh

install: build
	./scripts/install.sh

doctor:
	swift run -c release ImoCtl doctor

e2e-verify:
	swift run -c release ImoCtl e2e-verify
