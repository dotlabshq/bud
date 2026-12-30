.PHONY: run app open install clean dist

# Hızlı deneme: SwiftPM ile doğrudan çalıştır (macOS bildirimleri ve "oturum açınca başlat" bu modda kapalı)
run:
	swift run Bud

VERSION ?= 0.5.0

# build/Bud.app paketini üret
app:
	VERSION=$(VERSION) scripts/build-app.sh release

open: app
	open build/Bud.app

install: app
	-pkill -x Bud && sleep 1
	rm -rf /Applications/Bud.app
	cp -R build/Bud.app /Applications/
	open /Applications/Bud.app

# Başka bir Mac'e götürmek için: build/Bud-<sürüm>.zip (Apple Silicon, macOS 14+)
dist:
	VERSION=$(VERSION) scripts/build-app.sh release
	cd build && rm -f Bud-$(VERSION).zip && ditto -c -k --keepParent Bud.app Bud-$(VERSION).zip
	@echo "✓ build/Bud-$(VERSION).zip"

clean:
	rm -rf .build build
