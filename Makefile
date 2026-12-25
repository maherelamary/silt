# Silt
#
#   make run        run from source while developing
#   make app        build Silt.app (universal, signed)
#   make install    build, quit the running copy, install into /Applications
#   make dmg        build the disk image you hand to someone
#   make notarize   submit that disk image to Apple and staple the ticket
#
# Identity. Change these in one place if you fork this.
APP_NAME  := Silt
BUNDLE_ID := com.maherelamary.silt
VERSION   := 0.1.0
COPYRIGHT := Maher EL-Amary
BUILD_DIR := build

export APP_NAME BUNDLE_ID VERSION COPYRIGHT BUILD_DIR

.PHONY: help run test app install dmg notarize identities doctor clean
.DEFAULT_GOAL := help

help: ## Show this help
	@grep -E '^[a-z]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-9s\033[0m %s\n", $$1, $$2}'

run: ## Run from source (development)
	swift run $(APP_NAME)

test: ## Run the unit tests
	swift test

app: ## Build $(APP_NAME).app
	@Scripts/build-app.sh

install: app ## Install into /Applications and launch
	@Scripts/quit-app.sh
	@rm -rf "/Applications/$(APP_NAME).app"
# cp -R can drop the metadata a code signature covers; ditto does not.
	@ditto "$(BUILD_DIR)/$(APP_NAME).app" "/Applications/$(APP_NAME).app"
	@echo "==> Installed /Applications/$(APP_NAME).app"
	@open -a "/Applications/$(APP_NAME).app"

dmg: app ## Build a distributable disk image
	@Scripts/make-dmg.sh

notarize: dmg ## Sign, notarize and staple the disk image
	@Scripts/notarize.sh

identities: ## Test every signing certificate and report which ones work
	@Scripts/check-identities.sh

doctor: ## Print diagnostics when macOS refuses to launch the app
	@Scripts/doctor.sh $(ARGS)

clean: ## Remove build products
	swift package clean
	rm -rf $(BUILD_DIR)
