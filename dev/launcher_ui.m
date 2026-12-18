/* Native AppKit recreation using the original launcher's pinned bitmap resources. */
#import "launcher_ui.h"

static NSImage *launcherImage(NSString *directory,NSString *name,NSSize expected) {
    NSString *path=[[directory stringByAppendingPathComponent:name] stringByAppendingPathExtension:@"png"];
    NSImage *image=[[NSImage alloc] initWithContentsOfFile:path];
    if(!image || !NSEqualSizes(image.size,expected))
        [NSException raise:@"PCNativeLaunchError" format:@"Ungültige Launcher-Grafik: %@",path];
    return image;
}

@interface PCNLauncherWindow : NSWindow
@end
@implementation PCNLauncherWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface PCNLauncherCanvas : NSView
@property(nonatomic,strong) NSImage *background;
@end
@implementation PCNLauncherCanvas
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[NSColor colorWithCalibratedWhite:.055 alpha:1] setFill];
    NSRectFill(self.bounds);
    [self.background drawInRect:NSMakeRect(0,0,560,616) fromRect:NSZeroRect
        operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    NSRect footer=NSMakeRect(0,616,560,99);
    NSGradient *gradient=[[NSGradient alloc]
        initWithStartingColor:[NSColor colorWithCalibratedWhite:.17 alpha:1]
        endingColor:[NSColor colorWithCalibratedWhite:.055 alpha:1]];
    [gradient drawInRect:footer angle:90];
    [[NSColor colorWithCalibratedRed:.34 green:.40 blue:.42 alpha:1] setStroke];
    NSBezierPath *edge=[NSBezierPath bezierPathWithRect:NSInsetRect(footer,.5,.5)];
    edge.lineWidth=1;[edge stroke];
    [[NSColor colorWithCalibratedWhite:.04 alpha:1] setStroke];
    [NSBezierPath strokeLineFromPoint:NSMakePoint(2,618) toPoint:NSMakePoint(558,618)];
}
@end

@interface PCNArtworkButton : NSButton
@property(nonatomic,strong) NSImage *normalArtwork;
@property(nonatomic,strong) NSImage *hoverArtwork;
@property(nonatomic,copy) NSString *launchTarget;
@property(nonatomic,strong) NSTrackingArea *hoverTracking;
@property(nonatomic) BOOL pointerInside;
@end
@implementation PCNArtworkButton
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if(self.hoverTracking)[self removeTrackingArea:self.hoverTracking];
    self.hoverTracking=[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited|NSTrackingActiveInKeyWindow|NSTrackingInVisibleRect
        owner:self userInfo:nil];
    [self addTrackingArea:self.hoverTracking];
}
- (void)mouseEntered:(NSEvent *)event { (void)event;self.pointerInside=YES;self.needsDisplay=YES; }
- (void)mouseExited:(NSEvent *)event { (void)event;self.pointerInside=NO;self.needsDisplay=YES; }
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSImage *image=(self.pointerInside || self.highlighted)?self.hoverArtwork:self.normalArtwork;
    [image drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
        fraction:self.enabled?(self.highlighted?.82:1):.45 respectFlipped:YES hints:nil];
    if(self.window.firstResponder==self) {
        [NSGraphicsContext saveGraphicsState];
        NSSetFocusRingStyle(NSFocusRingOnly);
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,4,4) xRadius:5 yRadius:5] fill];
        [NSGraphicsContext restoreGraphicsState];
    }
}
@end

@interface PCNLauncherController ()
@property(nonatomic,strong,readwrite) NSWindow *window;
@property(nonatomic,strong,readwrite) NSPopUpButton *languageSelector;
@property(nonatomic,copy,readwrite,nullable) NSString *selectedTarget;
@property(nonatomic) BOOL runningModal;
@property(nonatomic,copy) NSString *gameData;
@end

@implementation PCNLauncherController
- (instancetype)initWithResources:(NSString *)resources language:(NSString *)language {
    self=[super init];
    if(!self)return nil;
    [NSApplication sharedApplication];
    self.gameData=resources;
    NSString *art=[resources stringByAppendingPathComponent:@"Launcher"];
    NSSize design=NSMakeSize(560,715);
    NSRect visible=NSScreen.mainScreen.visibleFrame;
    CGFloat scale=MIN(1.0,MIN((visible.size.width-40)/design.width,(visible.size.height-40)/design.height));
    if(scale<=0)scale=1;
    self.window=[[PCNLauncherWindow alloc] initWithContentRect:NSMakeRect(0,0,design.width*scale,design.height*scale)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    self.window.title=@"C&C Remastered Collection";
    self.window.releasedWhenClosed=NO;
    self.window.hasShadow=YES;
    self.window.movableByWindowBackground=YES;
    self.window.backgroundColor=NSColor.blackColor;
    self.window.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.window.delegate=self;
    self.window.preventsApplicationTerminationWhenModal=NO;
    PCNLauncherCanvas *canvas=[[PCNLauncherCanvas alloc] initWithFrame:NSMakeRect(0,0,design.width*scale,design.height*scale)];
    canvas.bounds=NSMakeRect(0,0,design.width,design.height);
    canvas.background=launcherImage(art,@"background",NSMakeSize(560,616));
    self.window.contentView=canvas;

    NSArray<NSDictionary *> *items=@[
        @{@"target":@"tiberian-dawn",@"art":@"tiberian-dawn",@"label":@"Command & Conquer: Tiberian Dawn",
          @"rect":[NSValue valueWithRect:NSMakeRect(25,277,255,208)]},
        @{@"target":@"red-alert",@"art":@"red-alert",@"label":@"Command & Conquer: Red Alert",
          @"rect":[NSValue valueWithRect:NSMakeRect(284,277,255,208)]},
        @{@"target":@"map-editor",@"art":@"map-editor",@"label":@"Map Editor",
          @"rect":[NSValue valueWithRect:NSMakeRect(25,489,515,99)]},
        @{@"target":@"close",@"art":@"close",@"label":@"Beenden",
          @"rect":[NSValue valueWithRect:NSMakeRect(516,15,30,30)]}
    ];
    NSMutableArray<NSView *> *keyViews=[NSMutableArray array];
    for(NSDictionary *item in items) {
        NSRect rect=[item[@"rect"] rectValue];
        PCNArtworkButton *button=[[PCNArtworkButton alloc] initWithFrame:rect];
        button.normalArtwork=launcherImage(art,[item[@"art"] stringByAppendingString:@"-normal"],rect.size);
        button.hoverArtwork=launcherImage(art,[item[@"art"] stringByAppendingString:@"-hover"],rect.size);
        button.launchTarget=item[@"target"];
        button.title=@"";
        button.bordered=NO;
        button.buttonType=NSButtonTypeMomentaryChange;
        button.target=self;
        button.action=@selector(selectTarget:);
        button.toolTip=item[@"label"];
        button.accessibilityLabel=item[@"label"];
        button.accessibilityIdentifier=item[@"target"];
        if([button.launchTarget isEqualToString:@"tiberian-dawn"])button.keyEquivalent=@"\r";
        if([button.launchTarget isEqualToString:@"close"])button.keyEquivalent=@"\033";
        [canvas addSubview:button];[keyViews addObject:button];
    }
    NSTextField *label=[NSTextField labelWithString:@"SPRACHE / LANGUAGE"];
    label.frame=NSMakeRect(25,633,183,18);
    label.font=[NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
    label.textColor=[NSColor colorWithCalibratedRed:.82 green:.84 blue:.84 alpha:1];
    [canvas addSubview:label];
    self.languageSelector=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(220,627,320,30) pullsDown:NO];
    self.languageSelector.font=[NSFont systemFontOfSize:13];
    self.languageSelector.accessibilityLabel=@"Sprache / Language";
    self.languageSelector.accessibilityIdentifier=@"language";
    NSArray<NSString *> *tokens=@[@"EN-US",@"DE-DE",@"FR-FR",@"ES-ES",@"PL-PL",@"RU-RU",@"ZH-CN",@"ZH-TW"];
    NSArray<NSString *> *names=@[@"English",@"Deutsch",@"Français",@"Español",@"Polski",@"Русский",@"简体中文",@"繁體中文"];
    for(NSUInteger i=0;i<tokens.count;i++) {
        [self.languageSelector addItemWithTitle:names[i]];
        self.languageSelector.lastItem.representedObject=tokens[i];
    }
    NSUInteger selection=[tokens indexOfObject:language];
    if(selection==NSNotFound)[NSException raise:@"PCNativeLaunchError" format:@"Unbekannte Sprache: %@",language];
    [self.languageSelector selectItemAtIndex:(NSInteger)selection];
    [canvas addSubview:self.languageSelector];
    NSButton *import=[NSButton buttonWithTitle:@"Steam-Spielordner importieren …" target:self action:@selector(importFolder:)];
    import.frame=NSMakeRect(25,667,214,30);
    import.title=@"Steam-Ordner importieren …";
    import.toolTip=@"Installierten Steam-Spielordner auswählen";
    import.accessibilityIdentifier=@"import-steam-folder";
    [canvas addSubview:import];[keyViews addObject:import];
    NSButton *files=[NSButton buttonWithTitle:@"Spieldateien öffnen" target:self action:@selector(openGameData:)];
    files.frame=NSMakeRect(244,667,151,30);
    files.toolTip=@"Importierten GameData-Ordner im Finder öffnen";
    files.accessibilityIdentifier=@"open-game-data";
    [canvas addSubview:files];[keyViews addObject:files];
    NSTextField *gameVersion=[NSTextField labelWithString:@"Game 1.153.11.25007"];
    gameVersion.frame=NSMakeRect(395,665,145,16);
    gameVersion.alignment=NSTextAlignmentRight;
    gameVersion.font=[NSFont systemFontOfSize:11];
    gameVersion.textColor=NSColor.secondaryLabelColor;
    [canvas addSubview:gameVersion];
    NSTextField *appVersion=[NSTextField labelWithString:@"App 1.0.0"];
    appVersion.frame=NSMakeRect(395,682,145,16);
    appVersion.alignment=NSTextAlignmentRight;
    appVersion.font=gameVersion.font;appVersion.textColor=gameVersion.textColor;
    [canvas addSubview:appVersion];
    [keyViews insertObject:self.languageSelector atIndex:0];
    for(NSUInteger i=0;i<keyViews.count;i++)keyViews[i].nextKeyView=keyViews[(i+1)%keyViews.count];
    self.window.initialFirstResponder=self.languageSelector;
    [self.window center];
    return self;
}
- (void)openGameData:(id)sender {
    (void)sender;
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:self.gameData isDirectory:YES]];
}
- (void)importFolder:(id)sender {
    (void)sender;
    self.selectedTarget=@"import";
    if(self.runningModal)[NSApp stopModalWithCode:NSModalResponseOK];
    [self.window orderOut:nil];
}
- (void)selectTarget:(PCNArtworkButton *)sender {
    self.selectedTarget=[sender.launchTarget isEqualToString:@"close"]?nil:sender.launchTarget;
    if(self.runningModal)[NSApp stopModalWithCode:self.selectedTarget?NSModalResponseOK:NSModalResponseCancel];
    [self.window orderOut:nil];
}
- (void)cancel:(id)sender {
    (void)sender;
    self.selectedTarget=nil;
    if(self.runningModal)[NSApp stopModalWithCode:NSModalResponseCancel];
    [self.window orderOut:nil];
}
- (BOOL)windowShouldClose:(NSWindow *)sender { (void)sender;[self cancel:nil];return NO; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    (void)sender;[self cancel:nil];return NSTerminateCancel;
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    (void)sender;(void)visible;[self.window makeKeyAndOrderFront:nil];return YES;
}
- (nullable NSString *)run {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSApp.delegate=self;
    NSMenu *menu=[NSMenu new];
    NSMenuItem *application=[NSMenuItem new];
    NSMenu *applicationMenu=[NSMenu new];
    NSMenuItem *quit=[[NSMenuItem alloc] initWithTitle:@"C&C Remastered Collection beenden" action:@selector(terminate:) keyEquivalent:@"q"];
    quit.target=NSApp;[applicationMenu addItem:quit];application.submenu=applicationMenu;[menu addItem:application];
    NSApp.mainMenu=menu;
    [NSApp finishLaunching];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    self.runningModal=YES;
    [NSApp runModalForWindow:self.window];
    self.runningModal=NO;
    NSApp.delegate=nil;
    [self.window orderOut:nil];
    return self.selectedTarget;
}
@end

NSString * _Nullable PCNChooseLaunchTarget(NSString *resources,NSString * _Nonnull * _Nonnull language) {
    PCNLauncherController *controller=[[PCNLauncherController alloc] initWithResources:resources language:*language];
    NSString *target=[controller run];
    if(target)*language=controller.languageSelector.selectedItem.representedObject;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    return target;
}
