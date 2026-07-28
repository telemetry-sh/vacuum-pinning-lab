V ?= v

.PHONY: all build test check run

all: build

build:
	mkdir -p build
	$(V) -prod -o build/vacuum-pinning-lab src/main.v

test:
	$(V) test tests

check: build test
	./build/vacuum-pinning-lab --json | jq --exit-status \
	  '.strategies[1].peak_pinned_tuples > 1900000 and .strategies[3].final_dead_tuples == 0' >/dev/null
	node --check public/app.js
	./tests/http-test.sh

run: build
	./build/vacuum-pinning-lab
