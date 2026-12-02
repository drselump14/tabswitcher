APP      := build/tabswitcher.app
DEST     := $(HOME)/Applications/tabswitcher.app
# A stable signing identity keeps the Accessibility grant across rebuilds.
# Ad-hoc (-) works but macOS will ask again after every build.
SIGN_ID  ?= linkroute-dev

.PHONY: build app install run clean

build:
	swift build -c release

app: build
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp .build/release/tabswitcher $(APP)/Contents/MacOS/
	cp Resources/Info.plist $(APP)/Contents/
	codesign --force --sign "$(SIGN_ID)" $(APP)

install: app
	-pkill -x tabswitcher
	rm -rf $(DEST)
	mkdir -p $(HOME)/Applications
	cp -R $(APP) $(DEST)
	open $(DEST)

run: app
	-pkill -x tabswitcher
	$(APP)/Contents/MacOS/tabswitcher

clean:
	rm -rf .build build
