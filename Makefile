APP_NAME = VoiceInputNext
BUNDLE_ID = com.voiceinputnext.app
BUILD_DIR = .build
RELEASE_DIR = $(BUILD_DIR)/release
APP_BUNDLE = $(BUILD_DIR)/$(APP_NAME).app
INSTALL_DIR = /Applications
RESOURCES_DIR = Resources
ENTITLEMENTS = Packaging/VoiceInputNext.entitlements
SIGN_IDENTITY ?= $(shell security find-identity -v -p codesigning | awk '/Apple Development:/ && $$0 !~ /CSSMERR_TP_CERT_REVOKED/ {print $$2; exit}')
BUILD_NUMBER := $(shell date +%Y%m%d.%H%M%S)

.PHONY: test build dev package release reset-tcc clean

test:
	swift test

define COPY_RESOURCES
	@TARGET="$(1)"; \
	if [ -d "$(RESOURCES_DIR)" ]; then \
		cp -R "$(RESOURCES_DIR)"/. "$$TARGET/Contents/Resources/"; \
	fi; \
	if [ -f "$$TARGET/Contents/Resources/AppIcon.icns" ]; then \
		/usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$$TARGET/Contents/Info.plist" 2>/dev/null \
			|| /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$$TARGET/Contents/Info.plist"; \
	fi
endef

define SIGN_APP
	@TARGET="$(1)"; \
	USED_CERT=0; \
	if [ -n "$(SIGN_IDENTITY)" ]; then \
		codesign --force --entitlements "$(ENTITLEMENTS)" --sign "$(SIGN_IDENTITY)" "$$TARGET"; \
		if spctl -a -vv "$$TARGET" 2>&1 | grep -q "CSSMERR_TP_CERT_REVOKED"; then \
			echo "⚠️  检测到本机 Apple Development 证书已被 Apple 吊销，自动改用 ad-hoc 签名以正常打开。"; \
			echo "   （如需后续每次重新编译不重置权限，可在 Xcode → Settings → Accounts → Manage Certificates 刷新证书）"; \
			codesign --force --sign - "$$TARGET"; \
		else \
			USED_CERT=1; \
			echo "✅ Signed build $(BUILD_NUMBER) → $$TARGET"; \
		fi; \
	else \
		codesign --force --sign - "$$TARGET"; \
	fi; \
	if [ "$$USED_CERT" = "0" ]; then \
		echo "✅ Ad-hoc signed build $(BUILD_NUMBER) → $$TARGET"; \
	fi
endef

build:
	swift build -c release
	rm -rf $(APP_BUNDLE)
	mkdir -p $(APP_BUNDLE)/Contents/MacOS
	mkdir -p $(APP_BUNDLE)/Contents/Resources
	cp $(RELEASE_DIR)/$(APP_NAME) $(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)
	cp Info.plist $(APP_BUNDLE)/Contents/Info.plist
	$(call COPY_RESOURCES,$(APP_BUNDLE))
	/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(BUILD_NUMBER)" $(APP_BUNDLE)/Contents/Info.plist
	$(call SIGN_APP,$(APP_BUNDLE))

# Fast dev loop: installs/updates /Applications/VoiceInputNext.app and launches it.
dev:
	swift build -c release
	-pkill -x $(APP_NAME) 2>/dev/null || true
	@sleep 0.3
	@if [ -d $(INSTALL_DIR)/$(APP_NAME).app ]; then \
		echo "♻️  Updating $(INSTALL_DIR)/$(APP_NAME).app"; \
	else \
		echo "📦 Installing $(INSTALL_DIR)/$(APP_NAME).app"; \
		mkdir -p $(INSTALL_DIR)/$(APP_NAME).app/Contents/MacOS; \
		mkdir -p $(INSTALL_DIR)/$(APP_NAME).app/Contents/Resources; \
	fi
	cp $(RELEASE_DIR)/$(APP_NAME) $(INSTALL_DIR)/$(APP_NAME).app/Contents/MacOS/$(APP_NAME)
	cp Info.plist $(INSTALL_DIR)/$(APP_NAME).app/Contents/Info.plist
	$(call COPY_RESOURCES,$(INSTALL_DIR)/$(APP_NAME).app)
	/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(BUILD_NUMBER)" $(INSTALL_DIR)/$(APP_NAME).app/Contents/Info.plist
	$(call SIGN_APP,$(INSTALL_DIR)/$(APP_NAME).app)
	@echo "🚀 Launching $(INSTALL_DIR)/$(APP_NAME).app (build $(BUILD_NUMBER))"
	open $(INSTALL_DIR)/$(APP_NAME).app

# Build distributable .app / .zip / .dmg into dist/ (auto-selects available cert)
package:
	./scripts/package.sh

# Public notarized release (requires Developer ID Application cert + NOTARY_PROFILE or APPLE_* env vars)
release:
	./scripts/package.sh --sign release --notarize

reset-tcc:
	tccutil reset Microphone $(BUNDLE_ID) || true
	tccutil reset Accessibility $(BUNDLE_ID) || true
	tccutil reset SpeechRecognition $(BUNDLE_ID) || true
	@echo "🧽 Reset TCC grants for $(BUNDLE_ID)"

clean:
	swift package clean
	rm -rf $(APP_BUNDLE) dist
