APP      := build/tabswitcher.app
DEST     := /Applications/tabswitcher.app
# A stable signing identity keeps the Accessibility grant across rebuilds.
# Ad-hoc (-) works but macOS will ask again after every build.
SIGN_ID  ?= linkroute-dev

.PHONY: build app icon install run clean

build:
	swift build -c release

app: build
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp .build/release/tabswitcher $(APP)/Contents/MacOS/
	mkdir -p $(APP)/Contents/Resources
	cp Resources/Info.plist $(APP)/Contents/
	cp Resources/AppIcon.icns $(APP)/Contents/Resources/
	[ ! -f Resources/AgyIcon.png ] || cp Resources/AgyIcon.png $(APP)/Contents/Resources/
	[ ! -f Resources/OpenCodeIcon.png ] || cp Resources/OpenCodeIcon.png $(APP)/Contents/Resources/
	codesign --force --sign "$(SIGN_ID)" $(APP)

# Regenerate Resources/AppIcon.icns from the SVG (needs rsvg-convert: brew install librsvg).
icon:
	rm -rf build/AppIcon.iconset
	mkdir -p build/AppIcon.iconset
	for s in 16 32 128 256 512; do \
	  rsvg-convert -w $$s -h $$s Resources/AppIcon.svg -o build/AppIcon.iconset/icon_$${s}x$${s}.png; \
	  rsvg-convert -w $$((s*2)) -h $$((s*2)) Resources/AppIcon.svg -o build/AppIcon.iconset/icon_$${s}x$${s}@2x.png; \
	done
	iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns

install: app
	-pkill -x tabswitcher && while pgrep -x tabswitcher >/dev/null; do sleep 0.1; done
	rm -rf $(DEST)
	cp -R $(APP) $(DEST)
	open $(DEST)

run: app
	-pkill -x tabswitcher && while pgrep -x tabswitcher >/dev/null; do sleep 0.1; done
	$(APP)/Contents/MacOS/tabswitcher

clean:
	rm -rf .build build
