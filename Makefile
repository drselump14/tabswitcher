APP      := build/tabswitcher.app
DEST     := /Applications/tabswitcher.app
# Ad-hoc signing (-) works everywhere, but macOS asks for Accessibility again
# after every build. A stable identity keeps the grant: put
# "SIGN_ID := <identity>" in local.mk (not tracked).
-include local.mk
SIGN_ID  ?= -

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
	@# LaunchServices can refuse (error -600) right after the old app quits.
	for i in 1 2 3 4 5; do open $(DEST) && exit 0; sleep 0.5; done; exit 1

run: app
	-pkill -x tabswitcher && while pgrep -x tabswitcher >/dev/null; do sleep 0.1; done
	$(APP)/Contents/MacOS/tabswitcher

clean:
	rm -rf .build build
