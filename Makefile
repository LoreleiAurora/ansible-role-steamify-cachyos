.PHONY: lint test test-wizard vm-up vm-down vm-ssh vm-status clean

# Lint the role and the test books (production profile, same as CI).
lint:
	ansible-lint --profile production

# Stub tests: preflight checks + role logic against the QEMU test VM.
test:
	./tests/run.sh

# Full smoke test with the real released steamify.sh bundle.
test-wizard:
	./tests/run.sh --wizard

vm-up:
	./tests/vm/vm.sh up

vm-down:
	./tests/vm/vm.sh down

vm-ssh:
	./tests/vm/vm.sh ssh

vm-status:
	./tests/vm/vm.sh status

# Delete the VM temp dir including the cached base image.
clean:
	./tests/vm/vm.sh clean
