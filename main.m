#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "OpenAIClient.h"
#import "Dictation.h"
#import "Screenshot.h"

static NSString *const ProviderSetting = @"aiProvider";
static NSString *const InstructionSetting = @"aiInstructions";
static NSString *const FontSizeSetting = @"readerFontSize";
static NSString *ModelSetting(AIProvider provider) {
    return provider == AIProviderGemini ? @"geminiModel" : @"openAIModel";
}

static NSString *SavedModel(AIProvider provider) {
    NSString *saved = provider == AIProviderOllama ? nil
        : [NSUserDefaults.standardUserDefaults stringForKey:ModelSetting(provider)];
    return saved.length ? saved : AIProviderDefaultModel(provider);
}
static NSString *const FrameName = @"BelowCameraReaderOverlay";

typedef NS_ENUM(UInt32, Shortcut) {
    ShortcutUp = 1, ShortcutDown, ShortcutPlay, ShortcutToggle
};

@interface PrompterPanel : NSPanel
@end

@implementation PrompterPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@interface OverlayGrip : NSView
@end

@implementation OverlayGrip
- (void)mouseDown:(NSEvent *)event { [self.window performWindowDragWithEvent:event]; }
- (void)drawRect:(NSRect)dirtyRect {
    [[NSColor colorWithWhite:1 alpha:0.22] setFill];
    NSRect grip = NSMakeRect(NSMidX(self.bounds) - 11, NSMidY(self.bounds) - 1.5, 22, 3);
    [[NSBezierPath bezierPathWithRoundedRect:grip xRadius:1.5 yRadius:1.5] fill];
}
@end

@interface ReaderScrollView : NSScrollView
@end

@implementation ReaderScrollView
- (void)layout {
    [super layout];
    CAGradientLayer *fade = (CAGradientLayer *)self.layer.mask;
    if (!fade) {
        fade = [CAGradientLayer layer];
        fade.colors = @[(__bridge id)NSColor.clearColor.CGColor, (__bridge id)NSColor.blackColor.CGColor,
                        (__bridge id)NSColor.blackColor.CGColor, (__bridge id)NSColor.clearColor.CGColor];
        self.layer.mask = fade;
    }
    CGFloat edge = MIN(0.20, 12.0 / MAX(1.0, NSHeight(self.bounds)));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    fade.frame = self.bounds;
    fade.locations = @[@0, @(edge), @(1 - edge), @1];
    [CATransaction commit];
}
@end

@interface Teleprompter : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate, NSTextFieldDelegate, NSStackViewDelegate>
- (void)handleShortcut:(Shortcut)shortcut;
@end

static OSStatus HandleHotKey(EventHandlerCallRef next, EventRef event, void *context) {
    EventHotKeyID hotKey;
    OSStatus status = GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID,
                                        NULL, sizeof(hotKey), NULL, &hotKey);
    if (status != noErr || hotKey.signature != 'BCam') return eventNotHandledErr;
    [(__bridge Teleprompter *)context handleShortcut:(Shortcut)hotKey.id];
    return noErr;
}

static NSButton *TextButton(NSString *title, id target, SEL action) {
    NSButton *button = [NSButton buttonWithTitle:title target:target action:action];
    button.bezelStyle = NSBezelStyleRounded;
    return button;
}

static NSButton *IconButton(NSString *symbol, NSString *label, id target, SEL action) {
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
    NSButton *button = [NSButton buttonWithImage:image target:target action:action];
    button.bezelStyle = NSBezelStyleAccessoryBarAction;
    button.toolTip = label;
    [button setAccessibilityLabel:label];
    return button;
}

static NSStackView *Row(NSArray<NSView *> *views) {
    NSStackView *row = [NSStackView stackViewWithViews:views];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = 7;
    return row;
}

static NSView *Spacer(void) {
    NSView *spacer = [[NSView alloc] initWithFrame:NSZeroRect];
    [spacer setContentHuggingPriority:NSLayoutPriorityDefaultLow
                      forOrientation:NSLayoutConstraintOrientationHorizontal];
    return spacer;
}

@implementation Teleprompter {
    PrompterPanel *_panel;
    NSStatusItem *_menuBar;
    NSTextView *_reader;
    NSScrollView *_scroll;
    NSStackView *_composer;
    NSStackView *_attachments;
    NSLayoutConstraint *_attachmentsWidth;
    NSLayoutConstraint *_composerWidth;
    NSLayoutConstraint *_statusWidth;
    NSButton *_pasteScreenshot;
    NSButton *_chooseScreenshot;
    NSTextField *_prompt;
    NSTextField *_attachmentLabel;
    NSTextField *_status;
    NSTextField *_fontLabel;
    NSButton *_removeAttachment;
    NSButton *_play;
    NSButton *_send;
    NSButton *_mic;
    NSButton *_clear;
    NSButton *_ask;
    NSSegmentedControl *_mode;
    NSTimer *_timer;
    NSSlider *_speed;
    NSPopover *_controls;
    CGFloat _fontSize;
    CGFloat _scrollPosition;
    BOOL _editingScript;
    BOOL _shortcutsReady;
    NSString *_script;
    NSString *_answer;
    NSString *_streamingAnswer;
    NSString *_attachment;
    NSString *_attachmentName;
    NSString *_model;
    NSString *_key;
    NSString *_chatStatus;
    NSMutableArray<NSDictionary *> *_turns;
    AIClient *_client;
    AIProvider _provider;
    NSPopUpButton *_providerField;
    NSSecureTextField *_keyField;
    NSTextField *_modelField;
    NSTextView *_instructionField;
    NSString *_instructions;
    Dictation *_dictation;
    NSURLSessionDataTask *_request;
    NSUUID *_requestID;
    EventHandlerRef _hotKeyHandler;
    EventHotKeyRef _hotKeys[4];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    _fontSize = [defaults objectForKey:FontSizeSetting]
        ? MIN(56, MAX(13, [defaults doubleForKey:FontSizeSetting])) : 29;
    NSInteger provider = [defaults integerForKey:ProviderSetting];
    _provider = provider >= AIProviderGemini && provider <= AIProviderOllama ? provider : AIProviderGemini;
    _model = SavedModel(_provider);
    _instructions = [defaults stringForKey:InstructionSetting] ?: @"";
    if (_provider != AIProviderOllama) _key = LoadAPIKey(_provider);
    _script = @"";
    _turns = [NSMutableArray array];
    _client = [AIClient new];
    _dictation = [Dictation new];
    [self buildMainMenu];
    [self buildPanel];
    [self buildMenuBar];
    [self registerShortcuts];

    [self refreshComposer];
    [self showOverlay];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)hasVisibleWindows {
    [self showOverlay];
    return NO;
}

- (void)buildMainMenu {
    NSMenu *main = [NSMenu new];
    NSMenuItem *app = [NSMenuItem new];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"Sightread"];
    [appMenu addItemWithTitle:@"Quit Sightread" action:@selector(terminate:) keyEquivalent:@"q"];
    app.submenu = appMenu;
    [main addItem:app];

    NSMenuItem *edit = [NSMenuItem new];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [editMenu addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [editMenu addItem:NSMenuItem.separatorItem];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    edit.submenu = editMenu;
    [main addItem:edit];
    NSApp.mainMenu = main;
}

- (void)buildPanel {
    NSWindowStyleMask mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                             NSWindowStyleMaskResizable | NSWindowStyleMaskNonactivatingPanel |
                             NSWindowStyleMaskFullSizeContentView;
    NSSize viewSize = NSMakeSize(504, 248);
    _panel = [[PrompterPanel alloc] initWithContentRect:NSMakeRect(0, 0, viewSize.width, viewSize.height)
                                            styleMask:mask backing:NSBackingStoreBuffered defer:NO];
    _panel.title = @"Sightread";
    _panel.titleVisibility = NSWindowTitleHidden;
    _panel.titlebarAppearsTransparent = YES;
    _panel.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    [_panel standardWindowButton:NSWindowCloseButton].hidden = YES;
    [_panel standardWindowButton:NSWindowMiniaturizeButton].hidden = YES;
    [_panel standardWindowButton:NSWindowZoomButton].hidden = YES;
    _panel.opaque = NO;
    _panel.backgroundColor = NSColor.clearColor;
    _panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _panel.delegate = self;
    _panel.minSize = NSMakeSize(395, 184);
    _panel.level = NSFloatingWindowLevel;
    _panel.floatingPanel = YES;
    _panel.hidesOnDeactivate = NO;
    _panel.releasedWhenClosed = NO;
    _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                NSWindowCollectionBehaviorFullScreenAuxiliary;
    // Legacy window-sharing API. Modern display captures can include this panel.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    _panel.sharingType = NSWindowSharingNone;
#pragma clang diagnostic pop

    NSView *content = _panel.contentView;
    content.wantsLayer = YES;
    content.layer.cornerRadius = 13;
    content.layer.masksToBounds = YES;
    NSVisualEffectView *glass = [[NSVisualEffectView alloc] initWithFrame:content.bounds];
    glass.material = NSVisualEffectMaterialHUDWindow;
    glass.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    glass.state = NSVisualEffectStateActive;
    glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [content addSubview:glass];
    NSView *tint = [[NSView alloc] initWithFrame:content.bounds];
    tint.wantsLayer = YES;
    tint.layer.backgroundColor = [NSColor colorWithSRGBRed:0.06 green:0.06 blue:0.09 alpha:0.24].CGColor;
    tint.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [content addSubview:tint];

    _mode = [NSSegmentedControl segmentedControlWithLabels:@[@"AI", @"Script"]
                                               trackingMode:NSSegmentSwitchTrackingSelectOne
                                                     target:self action:@selector(changeMode:)];
    _mode.selectedSegment = 0;
    _mode.segmentStyle = NSSegmentStyleCapsule;
    _mode.controlSize = NSControlSizeSmall;
    [_mode setAccessibilityLabel:@"Teleprompter mode"];

    _fontLabel = [NSTextField labelWithString:@""];
    _fontLabel.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    _fontLabel.textColor = NSColor.secondaryLabelColor;
    _play = IconButton(@"play.fill", @"Play auto-scroll (⌥⇧⌘P)", self, @selector(toggleAutoScroll:));
    _play.contentTintColor = [NSColor colorWithSRGBRed:0.82 green:0.78 blue:1.0 alpha:1.0];
    _speed = [NSSlider sliderWithValue:34 minValue:12 maxValue:120 target:self action:@selector(changeSpeed:)];
    _speed.continuous = YES;
    _speed.toolTip = @"Auto-scroll speed";
    [_speed setAccessibilityLabel:@"Auto-scroll speed"];
    [_speed setAccessibilityValueDescription:@"34 points per second"];
    _clear = TextButton(@"New chat", self, @selector(newChat:));
    _ask = IconButton(@"square.and.pencil", @"Focus the question field", self, @selector(focusQuestion:));
    NSButton *settings = IconButton(@"slider.horizontal.3", @"Text size, scroll speed and settings", self, @selector(showControls:));
    NSButton *hide = IconButton(@"xmark", @"Hide overlay (⌥⇧⌘H)", self, @selector(toggleOverlay:));
    OverlayGrip *grip = [OverlayGrip new];
    grip.toolTip = @"Drag to move the overlay";
    NSStackView *toolbar = Row(@[_mode, grip, _play, _ask, settings, hide]);
    toolbar.spacing = 3;
    for (NSButton *button in @[_play, _ask, settings, hide]) {
        button.bordered = NO;
        [button.widthAnchor constraintEqualToConstant:25].active = YES;
        [button.heightAnchor constraintEqualToConstant:23].active = YES;
    }
    [grip.heightAnchor constraintEqualToConstant:23].active = YES;
    [grip.widthAnchor constraintGreaterThanOrEqualToConstant:28].active = YES;
    [self buildControls];

    _scroll = [[ReaderScrollView alloc] initWithFrame:NSZeroRect];
    _scroll.wantsLayer = YES;
    _scroll.borderType = NSNoBorder;
    _scroll.hasVerticalScroller = YES;
    _scroll.autohidesScrollers = YES;
    _scroll.hasHorizontalScroller = NO;
    _scroll.drawsBackground = NO;
    _scroll.verticalScrollElasticity = NSScrollElasticityNone;
    _reader = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, viewSize.width, viewSize.height)];
    _reader.minSize = NSMakeSize(0, 0);
    _reader.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    _reader.verticallyResizable = YES;
    _reader.horizontallyResizable = NO;
    _reader.autoresizingMask = NSViewWidthSizable;
    _reader.textContainer.containerSize = NSMakeSize(viewSize.width, CGFLOAT_MAX);
    _reader.textContainer.widthTracksTextView = YES;
    _reader.textContainerInset = NSMakeSize(14, 13);
    _reader.richText = NO;
    _reader.importsGraphics = NO;
    _reader.editable = NO;
    _reader.selectable = YES;
    _reader.automaticQuoteSubstitutionEnabled = NO;
    _reader.automaticDashSubstitutionEnabled = NO;
    _reader.drawsBackground = NO;
    _reader.delegate = self;
    [_reader setAccessibilityLabel:@"Teleprompter text"];
    _scroll.documentView = _reader;

    _attachmentLabel = [NSTextField labelWithString:@""];
    _attachmentLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _attachmentLabel.textColor = NSColor.secondaryLabelColor;
    _attachmentLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    [_attachmentLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                               forOrientation:NSLayoutConstraintOrientationHorizontal];
    _removeAttachment = IconButton(@"xmark.circle", @"Remove screenshot", self, @selector(removeScreenshot:));
    _attachments = Row(@[_attachmentLabel, _removeAttachment, Spacer()]);

    _prompt = [NSTextField textFieldWithString:@""];
    _prompt.lineBreakMode = NSLineBreakByTruncatingTail;
    _prompt.cell.scrollable = YES;
    _prompt.delegate = self;
    [_prompt setAccessibilityLabel:@"Question for AI"];
    [_prompt setContentHuggingPriority:NSLayoutPriorityDefaultLow-1
                        forOrientation:NSLayoutConstraintOrientationHorizontal];
    _pasteScreenshot = IconButton(@"clipboard", @"Paste screenshot from clipboard", self, @selector(pasteScreenshot:));
    _chooseScreenshot = IconButton(@"paperclip", @"Choose screenshot file", self, @selector(chooseScreenshot:));
    _send = TextButton(@"Send", self, @selector(sendOrStop:));
    _send.bezelColor = [NSColor colorWithSRGBRed:0.39 green:0.34 blue:0.85 alpha:1];
    [_send.widthAnchor constraintGreaterThanOrEqualToConstant:56].active = YES;
    _mic = TextButton(@"Mic", self, @selector(toggleDictation:));
    [_mic.widthAnchor constraintGreaterThanOrEqualToConstant:48].active = YES;
    NSStackView *entry = Row(@[_prompt, _mic, _pasteScreenshot, _chooseScreenshot, _send]);

    _composer = [NSStackView stackViewWithViews:@[_attachments, entry]];
    _composer.orientation = NSUserInterfaceLayoutOrientationVertical;
    _composer.alignment = NSLayoutAttributeLeading;
    _composer.spacing = 3;
    _composer.detachesHiddenViews = YES;
    _composer.delegate = self;
    _attachmentsWidth = [_attachments.widthAnchor constraintEqualToAnchor:_composer.widthAnchor];
    _attachmentsWidth.active = YES;
    [entry.widthAnchor constraintEqualToAnchor:_composer.widthAnchor].active = YES;

    _status = [NSTextField wrappingLabelWithString:@""];
    _status.font = [NSFont systemFontOfSize:11];
    _status.textColor = NSColor.secondaryLabelColor;
    _status.maximumNumberOfLines = 2;
    [_status setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                     forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *layout = [NSStackView stackViewWithViews:@[toolbar, _scroll, _composer, _status]];
    layout.orientation = NSUserInterfaceLayoutOrientationVertical;
    layout.alignment = NSLayoutAttributeLeading;
    layout.spacing = 4;
    layout.detachesHiddenViews = YES;
    layout.delegate = self;
    layout.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:layout];
    [NSLayoutConstraint activateConstraints:@[
        [layout.topAnchor constraintEqualToAnchor:content.topAnchor constant:7],
        [layout.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-9],
        [layout.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:11],
        [layout.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-11],
        [_scroll.heightAnchor constraintGreaterThanOrEqualToConstant:44]
    ]];
    for (NSView *view in layout.arrangedSubviews) {
        NSLayoutConstraint *width = [view.widthAnchor constraintEqualToAnchor:layout.widthAnchor];
        if (view == _composer) _composerWidth = width;
        if (view == _status) _statusWidth = width;
        width.active = YES;
    }
    [_scroll setContentHuggingPriority:NSLayoutPriorityDefaultLow
                       forOrientation:NSLayoutConstraintOrientationVertical];
    for (NSView *view in @[toolbar, _composer, _status]) {
        [view setContentHuggingPriority:NSLayoutPriorityDefaultHigh
                         forOrientation:NSLayoutConstraintOrientationVertical];
    }

    [self positionUnderCamera:nil];
    [_panel setFrameUsingName:FrameName];
    [_panel setFrameAutosaveName:FrameName];
    [self loadReader];
}

- (void)stackView:(NSStackView *)stackView willDetachViews:(NSArray<NSView *> *)views {
    if ([views containsObject:_composer]) _composerWidth.active = NO;
    if ([views containsObject:_attachments]) _attachmentsWidth.active = NO;
    if ([views containsObject:_status]) _statusWidth.active = NO;
}

- (void)stackView:(NSStackView *)stackView didReattachViews:(NSArray<NSView *> *)views {
    if ([views containsObject:_composer]) _composerWidth.active = YES;
    if ([views containsObject:_attachments]) _attachmentsWidth.active = YES;
    if ([views containsObject:_status]) _statusWidth.active = YES;
}

- (void)buildControls {
    NSButton *smaller = IconButton(@"minus", @"Decrease text size", self, @selector(decreaseFont:));
    NSButton *larger = IconButton(@"plus", @"Increase text size", self, @selector(increaseFont:));
    NSButton *settings = TextButton(@"AI Settings", self, @selector(showSettings:));
    NSStackView *sizeRow = Row(@[[NSTextField labelWithString:@"Text size"], Spacer(), smaller, _fontLabel, larger]);
    NSStackView *speedRow = Row(@[[NSTextField labelWithString:@"Scroll speed"], _speed]);
    NSStackView *actions = Row(@[_clear, Spacer(), settings]);
    NSStackView *items = [NSStackView stackViewWithViews:@[sizeRow, speedRow, actions]];
    items.orientation = NSUserInterfaceLayoutOrientationVertical;
    items.alignment = NSLayoutAttributeLeading;
    items.spacing = 9;
    NSViewController *controller = [NSViewController new];
    controller.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 252, 115)];
    [controller.view addSubview:items];
    [NSLayoutConstraint activateConstraints:@[
        [items.leadingAnchor constraintEqualToAnchor:controller.view.leadingAnchor constant:12],
        [items.trailingAnchor constraintEqualToAnchor:controller.view.trailingAnchor constant:-12],
        [items.centerYAnchor constraintEqualToAnchor:controller.view.centerYAnchor],
        [sizeRow.widthAnchor constraintEqualToAnchor:items.widthAnchor],
        [speedRow.widthAnchor constraintEqualToAnchor:items.widthAnchor],
        [actions.widthAnchor constraintEqualToAnchor:items.widthAnchor],
        [_speed.widthAnchor constraintGreaterThanOrEqualToConstant:112]
    ]];
    _controls = [NSPopover new];
    _controls.behavior = NSPopoverBehaviorTransient;
    _controls.contentViewController = controller;
}

- (void)showControls:(NSButton *)sender {
    if (_controls.shown) {
        [_controls close];
    } else if (!_panel.attachedSheet) {
        [_controls showRelativeToRect:sender.bounds ofView:sender preferredEdge:NSRectEdgeMaxY];
    }
}

- (void)buildMenuBar {
    _menuBar = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    _menuBar.button.image = [NSImage imageWithSystemSymbolName:@"text.below.photo"
                                      accessibilityDescription:@"Sightread"];
    if (!_menuBar.button.image) _menuBar.button.title = @"S";
    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSString *appVersion = version.length ? [@"Sightread " stringByAppendingString:version] : @"Sightread";
    _menuBar.button.toolTip = appVersion;
    NSMenu *menu = [NSMenu new];
    [menu addItemWithTitle:appVersion action:NULL keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    NSArray *items = @[
        @[@"Show / Hide Overlay", NSStringFromSelector(@selector(toggleOverlay:))],
        @[@"Position Under Camera", NSStringFromSelector(@selector(positionUnderCamera:))],
        @[@"Settings…", NSStringFromSelector(@selector(showSettings:))]
    ];
    for (NSArray<NSString *> *item in items) {
        NSMenuItem *entry = [menu addItemWithTitle:item[0] action:NSSelectorFromString(item[1]) keyEquivalent:@""];
        entry.target = self;
    }
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Quit Sightread" action:@selector(terminate:) keyEquivalent:@"q"];
    _menuBar.menu = menu;
}

- (void)registerShortcuts {
    EventTypeSpec spec = { kEventClassKeyboard, kEventHotKeyPressed };
    if (InstallEventHandler(GetApplicationEventTarget(), HandleHotKey, 1, &spec,
                            (__bridge void *)self, &_hotKeyHandler) != noErr) return;
    UInt32 keys[] = { kVK_UpArrow, kVK_DownArrow, kVK_ANSI_P, kVK_ANSI_H };
    _shortcutsReady = YES;
    for (UInt32 index = 0; index < 4; index++) {
        EventHotKeyID hotKey = { 'BCam', index + 1 };
        OSStatus result = RegisterEventHotKey(keys[index], optionKey | shiftKey | cmdKey, hotKey,
                                             GetApplicationEventTarget(), 0, &_hotKeys[index]);
        if (result != noErr) _shortcutsReady = NO;
    }
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    [_dictation stop];
    [self stopAutoScroll];
    [_request cancel];
    for (int index = 0; index < 4; index++) {
        if (_hotKeys[index]) UnregisterEventHotKey(_hotKeys[index]);
    }
    if (_hotKeyHandler) RemoveEventHandler(_hotKeyHandler);
}

- (void)handleShortcut:(Shortcut)shortcut {
    if (shortcut == ShortcutToggle) {
        [self toggleOverlay:nil];
        return;
    }
    if (!_panel.isVisible || _panel.attachedSheet) return;
    switch (shortcut) {
        case ShortcutUp: [self scrollPage:-1]; break;
        case ShortcutDown: [self scrollPage:1]; break;
        case ShortcutPlay: [self toggleAutoScroll:nil]; break;
        case ShortcutToggle: break;
    }
}

- (void)toggleOverlay:(id)sender {
    if (_panel.isVisible) {
        [self stopDictation];
        [_controls close];
        if (_panel.attachedSheet) [_panel endSheet:_panel.attachedSheet returnCode:NSModalResponseCancel];
        [self stopAutoScroll];
        [_panel orderOut:sender];
    } else {
        [self showOverlay];
    }
}

- (void)showOverlay {
    NSRect frame = _panel.frame;
    NSRect titleBar = NSMakeRect(NSMinX(frame), NSMaxY(frame) - 24, NSWidth(frame), 24);
    BOOL canReachWindow = NO;
    for (NSScreen *screen in NSScreen.screens) {
        NSRect visibleTitleBar = NSIntersectionRect(titleBar, screen.visibleFrame);
        if (NSWidth(visibleTitleBar) >= 80 && NSHeight(visibleTitleBar) >= 12) {
            canReachWindow = YES;
            break;
        }
    }
    if (!canReachWindow) [self positionUnderCamera:nil];
    [_panel orderFrontRegardless];
}

- (void)positionUnderCamera:(id)sender {
    NSScreen *screen = NSScreen.mainScreen;
    for (NSScreen *candidate in NSScreen.screens) {
        NSNumber *displayID = candidate.deviceDescription[@"NSScreenNumber"];
        if (CGDisplayIsBuiltin(displayID.unsignedIntValue)) {
            screen = candidate;
            break;
        }
    }
    if (!screen) return;
    NSRect safe = screen.visibleFrame;
    NSRect frame = _panel.frame;
    frame.size.width = MIN(frame.size.width, NSWidth(safe));
    frame.size.height = MIN(frame.size.height, MAX(_panel.minSize.height, NSHeight(safe) - 10));
    frame.origin.x = NSMidX(safe) - NSWidth(frame) / 2;
    frame.origin.y = NSMaxY(safe) - NSHeight(frame) - 7;
    [_panel setFrame:frame display:YES];
    if (sender) [_panel orderFrontRegardless];
}

- (void)windowWillClose:(NSNotification *)notification {
    [self stopDictation];
    [self stopAutoScroll];
}

- (void)applyFont {
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.lineSpacing = _fontSize * 0.22;
    NSDictionary *style = @{
        NSFontAttributeName: [NSFont systemFontOfSize:_fontSize weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithWhite:0.92 alpha:1],
        NSParagraphStyleAttributeName: paragraph
    };
    [_reader.textStorage setAttributes:style range:NSMakeRange(0, _reader.string.length)];
    _reader.typingAttributes = style;
    _fontLabel.stringValue = [NSString stringWithFormat:@"%.0f", _fontSize];
}

- (void)loadReader {
    _reader.editable = _editingScript;
    _reader.string = _editingScript ? _script
        : (_streamingAnswer ?: _answer ?: @"Ask a question or attach a screenshot.");
    [self applyFont];
    [_reader setSelectedRange:NSMakeRange(0, 0)];
    [self scrollTo:0];
}

- (void)showPartialAnswer:(NSString *)answer {
    BOOL first = _streamingAnswer == nil;
    _streamingAnswer = answer;
    if (_editingScript) return;
    if (first) {
        [self stopAutoScroll];
        [self loadReader];
        return;
    }
    CGFloat offset = NSMinY(_scroll.contentView.bounds);
    _reader.string = answer;
    [self applyFont];
    [self scrollTo:offset];
}

- (void)adjustFont:(CGFloat)step {
    [self stopAutoScroll];
    _fontSize = MIN(56, MAX(13, _fontSize + step));
    [NSUserDefaults.standardUserDefaults setDouble:_fontSize forKey:FontSizeSetting];
    [self applyFont];
}

- (void)decreaseFont:(id)sender { [self adjustFont:-2]; }
- (void)increaseFont:(id)sender { [self adjustFont:2]; }

- (void)changeMode:(id)sender {
    [self stopDictation];
    [_panel makeFirstResponder:nil];
    [self stopAutoScroll];
    _editingScript = _mode.selectedSegment == 1;
    [self loadReader];
    [self refreshComposer];
}

- (void)focusQuestion:(id)sender {
    if (_editingScript) {
        _mode.selectedSegment = 0;
        [self changeMode:_mode];
    }
    if (!_dictation.active) [_panel makeFirstResponder:_prompt];
}

- (void)textDidChange:(NSNotification *)notification {
    if (_editingScript && notification.object == _reader) {
        _script = [_reader.string copy];
        [self refreshComposer];
    }
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)selector {
    if (control != _prompt || selector != @selector(insertNewline:) || editor.hasMarkedText) return NO;
    [self sendOrStop:control];
    return YES;
}

- (CGFloat)maximumScroll {
    if (_reader.layoutManager && _reader.textContainer) {
        [_reader.layoutManager ensureLayoutForTextContainer:_reader.textContainer];
    }
    return MAX(0, NSHeight(_reader.frame) - NSHeight(_scroll.contentView.bounds));
}

- (void)scrollTo:(CGFloat)offset {
    NSClipView *clip = _scroll.contentView;
    [clip scrollToPoint:NSMakePoint(0, MIN(MAX(0, offset), [self maximumScroll]))];
    [_scroll reflectScrolledClipView:clip];
}

- (void)scrollPage:(CGFloat)direction {
    [self stopAutoScroll];
    NSRect bounds = _scroll.contentView.bounds;
    [self scrollTo:NSMinY(bounds) + direction * NSHeight(bounds) * 0.7];
}

- (void)stopAutoScroll {
    [_timer invalidate];
    _timer = nil;
    _play.image = [NSImage imageWithSystemSymbolName:@"play.fill" accessibilityDescription:@"Play auto-scroll"];
    _play.toolTip = @"Play auto-scroll (⌥⇧⌘P)";
    [_play setAccessibilityLabel:@"Play auto-scroll"];
}

- (void)toggleAutoScroll:(id)sender {
    if (_timer) {
        [self stopAutoScroll];
        return;
    }
    CGFloat maximum = [self maximumScroll];
    if (maximum <= 0) return;
    _scrollPosition = NSMinY(_scroll.contentView.bounds);
    if (_scrollPosition >= maximum - 1) {
        _scrollPosition = 0;
        [self scrollTo:0];
    }
    __weak Teleprompter *weakSelf = self;
    _timer = [NSTimer timerWithTimeInterval:1.0/30.0 repeats:YES block:^(NSTimer *timer) {
        [weakSelf advanceAutoScroll];
    }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
    _play.image = [NSImage imageWithSystemSymbolName:@"pause.fill" accessibilityDescription:@"Pause auto-scroll"];
    _play.toolTip = @"Pause auto-scroll (⌥⇧⌘P)";
    [_play setAccessibilityLabel:@"Pause auto-scroll"];
}

- (void)advanceAutoScroll {
    if (!_panel.isVisible) {
        [self stopAutoScroll];
        return;
    }
    CGFloat visible = NSMinY(_scroll.contentView.bounds);
    if (fabs(visible - _scrollPosition) > 2) _scrollPosition = visible;
    _scrollPosition += _speed.doubleValue / 30.0;
    [self scrollTo:_scrollPosition];
    if (_scrollPosition >= [self maximumScroll]) [self stopAutoScroll];
}

- (void)changeSpeed:(id)sender {
    [_speed setAccessibilityValueDescription:
        [NSString stringWithFormat:@"%.0f points per second", _speed.doubleValue]];
}

- (void)refreshComposer {
    _composer.hidden = _editingScript;
    _prompt.placeholderString = _answer.length ? @"Ask a follow-up…" : @"Ask a question…";
    _ask.enabled = !_dictation.active;
    _clear.enabled = !_editingScript && (_request != nil || _answer != nil || _attachment != nil);
    _attachments.hidden = !_attachment;
    _pasteScreenshot.enabled = (_request == nil);
    _chooseScreenshot.enabled = (_request == nil);
    _attachmentLabel.stringValue = _attachmentName ?: @"";
    _removeAttachment.enabled = (_request == nil);
    BOOL editable = !_dictation.active;
    if (_prompt.isEditable != editable) _prompt.editable = editable;
    _mic.enabled = (_request == nil);
    NSString *micLabel = _dictation.active ? @"Stop dictation" : @"Start dictation";
    _mic.title = _dictation.active ? @"Stop mic" : @"Mic";
    _mic.toolTip = micLabel;
    [_mic setAccessibilityLabel:micLabel];
    _send.title = _request ? @"Stop" : @"Send";
    NSString *help = (_key.length || _provider == AIProviderOllama)
        ? @"" : [NSString stringWithFormat:@"Add your %@ key in AI Settings.", AIProviderName(_provider)];
    _status.stringValue = _editingScript
        ? (_script.length ? @"" : @"Type or paste a script above.")
        : (_chatStatus ?: help);
    if (!_status.stringValue.length && !_shortcutsReady) {
        _status.stringValue = @"A shortcut is occupied. Use the on-screen controls or the menu bar.";
    }
    _status.hidden = !_status.stringValue.length;
    _status.toolTip = _status.stringValue;
}

- (void)toggleDictation:(id)sender {
    if (_request || _editingScript) return;
    if (_dictation.active) {
        [self stopDictation];
        if (_panel.isKeyWindow) [_panel makeFirstResponder:_prompt];
        return;
    }
    [_panel makeFirstResponder:nil];
    NSString *draft = [_prompt.stringValue copy];
    _chatStatus = @"Listening… Tap the mic to stop, or Send when your words appear.";
    __weak Teleprompter *weakSelf = self;
    [_dictation startWithUpdate:^(NSString *text, BOOL finished, NSString *error) {
        Teleprompter *current = weakSelf;
        if (!current) return;
        if (text.length) {
            NSString *separator = draft.length && ![draft hasSuffix:@" "] ? @" " : @"";
            current->_prompt.stringValue = [NSString stringWithFormat:@"%@%@%@", draft, separator, text];
        }
        if (finished) {
            current->_chatStatus = error;
            [current refreshComposer];
        }
    }];
    [self refreshComposer];
}

- (void)stopDictation {
    if (!_dictation.active) return;
    [_dictation stop];
    _chatStatus = nil;
    [self refreshComposer];
}

- (void)attachData:(NSData *)data named:(NSString *)name {
    NSString *image = ScreenshotDataURL(data);
    if (!image) {
        _chatStatus = @"Couldn’t open that screenshot. Try a smaller PNG or JPEG.";
    } else {
        _attachment = image;
        _attachmentName = name;
        _chatStatus = _provider == AIProviderOllama ? @"The screenshot will be processed on this Mac."
            : [NSString stringWithFormat:@"The screenshot is sent to %@ when you press Send.", AIProviderName(_provider)];
    }
    [self refreshComposer];
}

- (void)pasteScreenshot:(id)sender {
    if (_request) return;
    NSPasteboard *clipboard = NSPasteboard.generalPasteboard;
    NSData *data = [clipboard dataForType:NSPasteboardTypePNG] ?: [clipboard dataForType:NSPasteboardTypeTIFF];
    if (data) {
        [self attachData:data named:@"Clipboard screenshot"];
        return;
    }
    NSArray<NSURL *> *files = [clipboard readObjectsForClasses:@[NSURL.class]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (files.firstObject.isFileURL) {
        [self attachFile:files.firstObject];
        return;
    }
    _chatStatus = @"Copy a screenshot first with ⌃⇧⌘4, then click Paste Screenshot.";
    [self refreshComposer];
}

- (void)attachFile:(NSURL *)file {
    NSNumber *size = nil;
    if (![file getResourceValue:&size forKey:NSURLFileSizeKey error:nil] ||
        size.unsignedLongLongValue > 40 * 1024 * 1024) {
        _chatStatus = @"Choose an accessible image file under 40 MB.";
        [self refreshComposer];
        return;
    }
    [self attachData:[NSData dataWithContentsOfURL:file options:NSDataReadingMappedIfSafe error:nil]
               named:file.lastPathComponent];
}

- (void)chooseScreenshot:(id)sender {
    if (_request || _panel.attachedSheet) return;
    NSOpenPanel *picker = [NSOpenPanel openPanel];
    picker.allowedContentTypes = @[UTTypeImage];
    picker.allowsMultipleSelection = NO;
    picker.canChooseDirectories = NO;
    picker.prompt = @"Attach";
    [picker beginSheetModalForWindow:_panel completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && picker.URL) [self attachFile:picker.URL];
    }];
}

- (void)removeScreenshot:(id)sender {
    _attachment = nil;
    _attachmentName = nil;
    _chatStatus = nil;
    [self refreshComposer];
}

- (void)settingsProviderChanged:(id)sender {
    AIProvider provider = _providerField.indexOfSelectedItem;
    BOOL local = provider == AIProviderOllama;
    _keyField.enabled = !local;
    _keyField.placeholderString = local ? @"No key needed"
        : (provider == AIProviderGemini ? @"Google AI Studio key" : @"OpenAI API key");
    _keyField.stringValue = local ? @"" : (LoadAPIKey(provider) ?: @"");
    _modelField.stringValue = SavedModel(provider);
    _modelField.editable = !local;
}

- (void)showSettings:(id)sender {
    [_controls close];
    if (_panel.attachedSheet) return;
    [self stopDictation];
    [_panel makeKeyAndOrderFront:nil];
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"AI Settings";
    alert.informativeText = @"The conversation prompt applies to every AI reply. API keys are stored in Keychain.";
    [alert addButtonWithTitle:@"Save"];
    [alert addButtonWithTitle:@"Cancel"];

    _providerField = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (AIProvider provider = AIProviderGemini; provider <= AIProviderOllama; provider++) {
        [_providerField addItemWithTitle:AIProviderName(provider)];
    }
    [_providerField selectItemAtIndex:_provider];
    _providerField.target = self;
    _providerField.action = @selector(settingsProviderChanged:);
    [_providerField setAccessibilityLabel:@"AI provider"];
    _keyField = [[NSSecureTextField alloc] initWithFrame:NSZeroRect];
    [_keyField setAccessibilityLabel:@"API key"];
    _modelField = [NSTextField textFieldWithString:@""];
    [_modelField setAccessibilityLabel:@"Model ID"];
    [self settingsProviderChanged:nil];

    NSScrollView *instructionScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 240, 92)];
    instructionScroll.borderType = NSBezelBorder;
    instructionScroll.hasVerticalScroller = YES;
    instructionScroll.autohidesScrollers = YES;
    _instructionField = [[NSTextView alloc] initWithFrame:instructionScroll.contentView.bounds];
    _instructionField.font = [NSFont systemFontOfSize:13];
    _instructionField.string = _instructions;
    _instructionField.richText = NO;
    _instructionField.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    _instructionField.verticallyResizable = YES;
    _instructionField.autoresizingMask = NSViewWidthSizable;
    _instructionField.textContainer.widthTracksTextView = YES;
    _instructionField.textContainerInset = NSMakeSize(6, 5);
    [_instructionField setAccessibilityLabel:@"Conversation prompt"];
    _instructionField.toolTip = @"Saved instructions for every AI request. Leave blank for the default.";
    instructionScroll.documentView = _instructionField;

    NSGridView *fields = [NSGridView gridViewWithViews:@[
        @[[NSTextField labelWithString:@"Provider"], _providerField],
        @[[NSTextField labelWithString:@"API key"], _keyField],
        @[[NSTextField labelWithString:@"Model ID"], _modelField]
    ]];
    fields.columnSpacing = 12;
    fields.rowSpacing = 9;
    [fields columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    [fields columnAtIndex:1].xPlacement = NSGridCellPlacementFill;
    [_keyField.widthAnchor constraintGreaterThanOrEqualToConstant:220].active = YES;
    NSTextField *promptLabel = [NSTextField labelWithString:@"Conversation prompt"];
    promptLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    NSStackView *layout = [NSStackView stackViewWithViews:@[promptLabel, instructionScroll, fields]];
    layout.orientation = NSUserInterfaceLayoutOrientationVertical;
    layout.alignment = NSLayoutAttributeLeading;
    layout.spacing = 8;
    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 340, 205)];
    [accessory addSubview:layout];
    [NSLayoutConstraint activateConstraints:@[
        [layout.topAnchor constraintEqualToAnchor:accessory.topAnchor],
        [layout.leadingAnchor constraintEqualToAnchor:accessory.leadingAnchor],
        [layout.trailingAnchor constraintEqualToAnchor:accessory.trailingAnchor],
        [instructionScroll.widthAnchor constraintEqualToAnchor:layout.widthAnchor],
        [instructionScroll.heightAnchor constraintEqualToConstant:92],
        [fields.widthAnchor constraintEqualToAnchor:layout.widthAnchor]
    ]];
    alert.accessoryView = accessory;
    alert.window.initialFirstResponder = _providerField;
    [alert beginSheetModalForWindow:_panel completionHandler:^(NSModalResponse result) {
        if (result == NSAlertFirstButtonReturn) [self saveAISettings];
        self->_providerField = nil;
        self->_keyField = nil;
        self->_modelField = nil;
        self->_instructionField = nil;
    }];
}

- (void)saveAISettings {
    AIProvider provider = _providerField.indexOfSelectedItem;
    NSCharacterSet *whitespace = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *key = [_keyField.stringValue stringByTrimmingCharactersInSet:whitespace];
    NSString *model = [_modelField.stringValue stringByTrimmingCharactersInSet:whitespace];
    NSString *instructions = [_instructionField.string stringByTrimmingCharactersInSet:whitespace];
    if ([key rangeOfCharacterFromSet:whitespace].location != NSNotFound) {
        _chatStatus = @"The API key contains whitespace. Check it in AI Settings.";
    } else if (provider != AIProviderOllama && ![(LoadAPIKey(provider) ?: @"") isEqualToString:key] &&
               !SaveAPIKey(provider, key)) {
        _chatStatus = @"Couldn’t update Keychain. Check your login keychain and retry.";
    } else {
        BOOL instructionsChanged = ![_instructions isEqualToString:instructions];
        if (_provider != provider || ![(_key ?: @"") isEqualToString:key] || instructionsChanged) {
            [self stopRequest];
            [self stopAutoScroll];
            // Older replies should not guide a conversation under new instructions.
            [_turns removeAllObjects];
            _answer = nil;
            if (!_editingScript) [self loadReader];
        }
        _provider = provider;
        _key = provider == AIProviderOllama ? nil : key;
        _instructions = instructions;
        _model = (provider == AIProviderOllama || !model.length) ? AIProviderDefaultModel(provider) : model;
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        [defaults setInteger:provider forKey:ProviderSetting];
        [defaults setObject:_instructions forKey:InstructionSetting];
        if (provider != AIProviderOllama) [defaults setObject:_model forKey:ModelSetting(provider)];
        _chatStatus = instructionsChanged ? @"Conversation prompt saved. Started a fresh chat." : nil;
    }
    [self refreshComposer];
}

- (void)stopRequest {
    [_request cancel];
    _request = nil;
    _requestID = nil;
    if (_streamingAnswer) {
        _streamingAnswer = nil;
        if (!_editingScript) {
            [self stopAutoScroll];
            [self loadReader];
        }
    }
}

- (void)newChat:(id)sender {
    [_controls close];
    [self stopDictation];
    [self stopRequest];
    [self stopAutoScroll];
    [_turns removeAllObjects];
    _answer = nil;
    [self clearQuestionDraft];
    [self removeScreenshot:nil];
    [self loadReader];
    [_panel makeFirstResponder:_prompt];
}

- (NSString *)questionDraft {
    return _prompt.currentEditor.string ?: _prompt.stringValue;
}

- (void)clearQuestionDraft {
    NSText *editor = _prompt.currentEditor;
    _prompt.stringValue = @"";
    editor.string = @"";
}

- (void)sendOrStop:(id)sender {
    if (_request) {
        if (sender == _send) {
            [self stopRequest];
            _chatStatus = @"Stopped. Your draft is ready to resend.";
            [self refreshComposer];
        }
        return;
    }
    if (_provider != AIProviderOllama && !_key.length) {
        [self showSettings:nil];
        return;
    }
    [self stopDictation];
    NSString *submittedDraft = [[self questionDraft] copy];
    NSString *question = [submittedDraft stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!question.length && !_attachment) return;
    if (question.length > 12000) {
        _chatStatus = @"Shorten this question to 12,000 characters or fewer.";
        [self refreshComposer];
        return;
    }
    NSString *image = _attachment;
    NSMutableArray *content = [NSMutableArray arrayWithObject:@{
        @"type": @"input_text",
        @"text": question.length ? question : @"Describe this screenshot and answer any question visible in it."
    }];
    if (image) {
        [content addObject:@{ @"type": @"input_image", @"image_url": image, @"detail": @"high" }];
    }
    NSDictionary *user = @{ @"role": @"user", @"content": content };
    NSMutableArray *input = [_turns mutableCopy];
    [input addObject:user];

    NSUUID *requestID = [NSUUID UUID];
    _requestID = requestID;
    _chatStatus = [NSString stringWithFormat:@"Waiting for %@…", AIProviderName(_provider)];
    [self stopAutoScroll];
    if (_panel.isKeyWindow && !_prompt.currentEditor) [_panel makeFirstResponder:_prompt];
    _request = [_client answerForModel:_model provider:_provider key:_key instructions:_instructions turns:input
        partial:^(NSString *text) {
            if (![self->_requestID isEqual:requestID]) return;
            if (!self->_streamingAnswer) {
                self->_chatStatus = @"Receiving reply…";
                [self refreshComposer];
            }
            [self showPartialAnswer:text];
        } completion:^(NSString *answer, NSString *error) {
        if (![self->_requestID isEqual:requestID]) return;
        self->_requestID = nil;
        self->_request = nil;
        NSString *preview = self->_streamingAnswer;
        self->_streamingAnswer = nil;
        if (answer.length) {
            if (image) {
                // Keep the most recent screenshot for follow-ups, with a bounded request size.
                for (NSUInteger index = 0; index < self->_turns.count; index += 2) {
                    NSDictionary *previous = self->_turns[index];
                    NSArray *parts = previous[@"content"];
                    if (parts.count > 1) {
                        self->_turns[index] = @{ @"role": @"user", @"content": @[parts.firstObject] };
                    }
                }
            }
            [self->_turns addObject:user];
            [self->_turns addObject:@{ @"role": @"assistant", @"content": answer }];
            if (self->_turns.count > 10) [self->_turns removeObjectsInRange:NSMakeRange(0, 2)];
            self->_answer = answer;
            if ([[self questionDraft] isEqualToString:submittedDraft]) [self clearQuestionDraft];
            [self removeScreenshot:nil];
            if (!self->_editingScript && ![preview isEqualToString:answer]) {
                [self stopAutoScroll];
                [self loadReader];
            }
        } else if (preview && !self->_editingScript) {
            [self stopAutoScroll];
            [self loadReader];
        }
        self->_chatStatus = error;
        [self refreshComposer];
    }];
    [self refreshComposer];
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *application = NSApplication.sharedApplication;
        [application setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) Teleprompter *delegate = [Teleprompter new];
        application.delegate = delegate;
        [application run];
    }
    return 0;
}
