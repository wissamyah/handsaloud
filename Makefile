.PHONY: setup app run install dmg test check render mock clean

setup:   ## Create .env from the example
	@test -e .env || (cp .env.example .env && chmod 600 .env)
	@echo "Add your OpenRouter key to .env, then run: make run"

app:     ## Build build/Handsaloud.app
	@scripts/build-app.sh

run: app ## Build and open the app
	@open build/Handsaloud.app

install: app ## Copy the app to /Applications
	@rm -rf /Applications/Handsaloud.app
	@cp -R build/Handsaloud.app /Applications/
	@mkdir -p "$(HOME)/Library/Application Support/Handsaloud"
	@test -e "$(HOME)/Library/Application Support/Handsaloud/.env" || test ! -e .env || install -m 600 .env "$(HOME)/Library/Application Support/Handsaloud/.env"
	@echo "Installed in /Applications. Its settings are in ~/Library/Application Support/Handsaloud/.env"

dmg:     ## Build a disk image for sharing, in build
	@scripts/make-dmg.sh

test:    ## Run the tests
	swift test

check:   ## Try screen capture, private mode, schedules and the tool connection for real
	scripts/check.sh

render:  ## Draw the interface to build/images
	swift run Handsaloud --render build/images

mock:    ## A local stand-in for OpenRouter, for trying things without a key
	python3 scripts/mock-openrouter.py

clean:
	rm -rf .build build
