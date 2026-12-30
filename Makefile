.PHONY: run app open install clean dist

# Quick try: run directly with SwiftPM (macOS notifications and "Open at login" are off in this mode)
run:
	swift run Bud

VERSION ?= 0.6.1

# Build build/Bud.app
app:
	VERSION=$(VERSION) scripts/build-app.sh release

open: app
	open build/Bud.app

install: app
	-pkill -x Bud && sleep 1
	rm -rf /Applications/Bud.app
	cp -R build/Bud.app /Applications/
	open /Applications/Bud.app

# To take it to another Mac: build/Bud-<version>.zip (Apple silicon, macOS 14+)
dist:
	VERSION=$(VERSION) scripts/build-app.sh release
	cd build && rm -f Bud-$(VERSION).zip && ditto -c -k --keepParent Bud.app Bud-$(VERSION).zip
	@echo "✓ build/Bud-$(VERSION).zip"

clean:
	rm -rf .build build
