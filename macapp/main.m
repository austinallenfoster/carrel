// Install Haint Blue: a small Mac app that turns this Mac into a Haint Blue.
//
// It checks the Mac, downloads the Haint Blue installer image (haintblue.app hands out a
// short-lived download link for it; the app checks what arrives against the image's SHA-256,
// built into the app), makes room for it on the
// Mac's own drive (a FAT32 partition named CARRELINST, made by carrel-mac-helper with
// the administrator password), and explains the one restart (holding Option). From there
// the Haint Blue installer replaces macOS. Nothing is erased until the person confirms again
// on the installer's own screen after the restart.
//
// Plain Objective-C and AppKit, built for macOS 10.13 and later (2011 MacBook Airs stop
// at 10.13), Intel and Apple silicon. Built by tools/build-macapp.sh.
#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonDigest.h>

// Where the app asks for the image's download link: GET <this>?v=<version> answers
// {"url": "https://..."} (a short-lived signed link) or {"error": "words for the person"}.
// Info.plist's CarrelImageAPI can point it elsewhere for testing.
static NSString *const kImageAPI = @"https://haintblue.app/api/image";

typedef NS_ENUM(NSInteger, Stage) { StageWelcome, StageChecking, StageProblem, StageWarning,
    StageDownloading, StageVerifying, StagePreparing, StageDone, StageError };

@interface AppDelegate : NSObject <NSApplicationDelegate, NSURLSessionDownloadDelegate>
@property (strong) NSWindow *window;
@property (strong) NSTextField *title, *body;
@property (strong) NSProgressIndicator *bar, *spinner;
@property (strong) NSButton *primary, *secondary, *agree;
@property (assign) Stage stage;
@property (strong) NSDictionary *check;
@property (strong) NSURLSession *session;
@property (strong) NSURLSessionDownloadTask *task;
@property (copy) NSString *version, *isoSHA, *isoPath;
@property (assign) BOOL selftest;
@property (copy) NSString *shotsDir;
@end

@implementation AppDelegate

#pragma mark - Paths and settings

- (NSString *)resource:(NSString *)name { return [[NSBundle mainBundle] pathForResource:name ofType:nil]; }
- (NSString *)helper { return [self resource:@"carrel-mac-helper"]; }
- (NSString *)payload { return [self resource:@"payload"]; }
- (NSString *)cacheDir {
    NSString *d = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/Haint Blue"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}

#pragma mark - Window

- (NSTextField *)label:(NSRect)r size:(CGFloat)size bold:(BOOL)bold {
    NSTextField *t = [[NSTextField alloc] initWithFrame:r];
    t.editable = NO; t.selectable = NO; t.bezeled = NO; t.drawsBackground = NO;
    t.font = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    t.cell.wraps = YES; t.cell.lineBreakMode = NSLineBreakByWordWrapping;
    [self.window.contentView addSubview:t];
    return t;
}

- (void)buildWindow {
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 580, 470)
        styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable)
        backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"Install Haint Blue";
    NSView *v = self.window.contentView;
    v.wantsLayer = YES;
    v.layer.backgroundColor = [NSColor colorWithCalibratedRed:0.965 green:0.957 blue:0.937 alpha:1].CGColor;

    NSImage *logo = [[NSImage alloc] initWithContentsOfFile:[self resource:@"logo.png"]];
    NSImageView *iv = [[NSImageView alloc] initWithFrame:NSMakeRect(140, 330, 300, 120)];
    iv.image = logo; iv.imageScaling = NSImageScaleProportionallyUpOrDown;
    [v addSubview:iv];

    self.title = [self label:NSMakeRect(40, 280, 500, 34) size:20 bold:YES];
    self.body = [self label:NSMakeRect(40, 95, 500, 185) size:13 bold:NO];
    self.title.textColor = self.body.textColor = [NSColor colorWithCalibratedWhite:0.11 alpha:1];

    self.agree = [NSButton checkboxWithTitle:@"I've copied everything I want to keep off this Mac."
                                      target:self action:@selector(agreeChanged:)];
    self.agree.frame = NSMakeRect(38, 70, 500, 22);
    [v addSubview:self.agree];

    self.bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(40, 72, 500, 20)];
    self.bar.indeterminate = NO; self.bar.minValue = 0; self.bar.maxValue = 1;
    [v addSubview:self.bar];
    self.spinner = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(40, 72, 20, 20)];
    self.spinner.style = NSProgressIndicatorStyleSpinning;
    [v addSubview:self.spinner];

    self.primary = [NSButton buttonWithTitle:@"Continue" target:self action:@selector(primaryClicked:)];
    self.primary.frame = NSMakeRect(330, 20, 220, 32);
    self.primary.keyEquivalent = @"\r";
    [v addSubview:self.primary];
    self.secondary = [NSButton buttonWithTitle:@"Quit" target:self action:@selector(secondaryClicked:)];
    self.secondary.frame = NSMakeRect(200, 20, 130, 32);
    [v addSubview:self.secondary];

    [self.window center];
}

- (void)show:(Stage)stage title:(NSString *)title body:(NSString *)body
     primary:(NSString *)primary secondary:(NSString *)secondary {
    self.stage = stage;
    self.title.stringValue = title;
    self.body.stringValue = body;
    self.primary.title = primary ?: @"";
    self.primary.hidden = primary == nil;
    self.primary.enabled = YES;
    self.secondary.title = secondary ?: @"";
    self.secondary.hidden = secondary == nil;
    self.agree.hidden = stage != StageWarning;
    self.bar.hidden = stage != StageDownloading;
    BOOL busy = stage == StageChecking || stage == StageVerifying || stage == StagePreparing;
    self.spinner.hidden = !busy;
    if (busy) [self.spinner startAnimation:nil]; else [self.spinner stopAnimation:nil];
    if (stage == StageWarning) { self.agree.state = NSControlStateValueOff; self.primary.enabled = NO; }
}

#pragma mark - Stages

- (void)welcome {
    [self show:StageWelcome title:@"Turn this Mac into a Haint Blue"
          body:[NSString stringWithFormat:
                @"Haint Blue is a writing machine: it opens Google Docs and Microsoft Word, and nothing else. "
                @"No browser, no apps, no notifications.\n\n"
                @"Installing replaces macOS on this Mac. It takes about 30 minutes:\n"
                @"  1.  This app checks the Mac and downloads Haint Blue %@ (1.3 GB).\n"
                @"  2.  It makes room for the installer and asks you to restart.\n"
                @"  3.  The installer erases the Mac and sets up Haint Blue, with no internet needed.\n\n"
                @"Keep the Mac plugged in.", self.version]
       primary:@"Continue" secondary:@"Quit"];
}

- (void)runCheck {
    [self show:StageChecking title:@"Checking this Mac…" body:@"" primary:nil secondary:@"Quit"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *out = [self run:@"/bin/bash" args:@[[self helper], @"check"] status:NULL];
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        for (NSString *line in [out componentsSeparatedByString:@"\n"]) {
            NSRange eq = [line rangeOfString:@"="];
            if (eq.location != NSNotFound)
                d[[line substringToIndex:eq.location]] = [line substringFromIndex:eq.location + 1];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ self.check = d; [self judge]; });
    });
}

// --screenshots DIR: draws every screen to DIR/<n>-<name>.png (for CI; changes nothing).
- (void)shot:(NSString *)name {
    NSView *v = self.window.contentView;
    [v layoutSubtreeIfNeeded];
    NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:[self.shotsDir stringByAppendingPathComponent:[name stringByAppendingString:@".png"]] atomically:YES];
}

- (void)screenshots {
    [self welcome]; [self shot:@"1-welcome"];
    self.check = @{@"supported": @"yes", @"filevault": @"on", @"free_gb": @"50"}; [self judge]; [self shot:@"2-filevault"];
    self.check = @{@"supported": @"no", @"reason": @"Apple silicon Macs (M1 and later) can't run Haint Blue."}; [self judge]; [self shot:@"3-unsupported"];
    self.check = @{@"supported": @"yes", @"filevault": @"off", @"free_gb": @"50", @"power": @"battery"}; [self judge]; [self shot:@"4-warning"];
    [self show:StageDownloading title:@"Downloading Haint Blue…" body:@"" primary:nil secondary:@"Cancel"];
    [self URLSession:self.session downloadTask:self.task didWriteData:0 totalBytesWritten:600000000 totalBytesExpectedToWrite:1400000000];
    [self shot:@"5-downloading"];
    [self show:StagePreparing title:@"Making room for the installer…"
          body:@"Type this Mac's password when asked.\n\nThis shrinks macOS a little and copies the Haint Blue installer "
               @"into the space. It takes a few minutes; your files aren't touched." primary:nil secondary:nil];
    [self shot:@"6-preparing"];
    [self done]; [self shot:@"7-done"];
    [self fail:@"Couldn't make room for the installer: macOS couldn't make room on the drive\n\nNothing was erased."]; [self shot:@"8-error"];
    printf("screenshots written\n");
    [NSApp terminate:nil];
}

- (void)judge {
    NSDictionary *c = self.check;
    if (self.selftest && !self.shotsDir) {
        printf("selftest: check %s\n", c.description.UTF8String);
        printf("selftest ok\n");
        [NSApp terminate:nil];
        return;
    }
    if ([c[@"supported"] isEqual:@"no"]) {
        [self show:StageProblem title:@"Haint Blue can't run on this Mac"
              body:[NSString stringWithFormat:@"%@\n\nHaint Blue runs on Intel MacBook Airs from 2011–2017 and MacBook Pros "
                    @"without Touch Bar from 2012–2015. Nothing on this Mac was changed.", c[@"reason"]]
           primary:nil secondary:@"Quit"];
        return;
    }
    if ([c[@"filevault"] isEqual:@"on"] || [c[@"corestorage"] isEqual:@"yes"]) {
        [self show:StageProblem title:@"Turn off FileVault first"
              body:@"FileVault encrypts this Mac's drive, which stops the installer from making room.\n\n"
                   @"Open System Preferences → Security & Privacy → FileVault, click the lock to make changes, "
                   @"and choose Turn Off FileVault. It takes a while to finish (it shows progress there); "
                   @"keep the Mac plugged in. Then come back and click Check Again."
           primary:@"Check Again" secondary:@"Quit"];
        return;
    }
    if (![c[@"existing"] isEqual:@"yes"] && [c[@"free_gb"] integerValue] < 7) {
        [self show:StageProblem title:@"Free up some space first"
              body:[NSString stringWithFormat:@"The installer needs about 7 GB of free space on this Mac (it has %@ GB free). "
                    @"Delete or move some large files, empty the Trash, then click Check Again.", c[@"free_gb"]]
           primary:@"Check Again" secondary:@"Quit"];
        return;
    }
    NSMutableString *notes = [NSMutableString string];
    if ([c[@"supported"] isEqual:@"untested"]) [notes appendFormat:@"Note: %@\n\n", c[@"reason"]];
    if ([c[@"power"] isEqual:@"battery"]) [notes appendString:@"Plug in your charger before you go on.\n\n"];
    [self show:StageWarning title:@"Everything on this Mac will be erased"
          body:[NSString stringWithFormat:@"%@"
                @"Installing Haint Blue replaces macOS. Your files, photos, apps and accounts on this Mac will be gone, "
                @"so copy anything you want to keep to another computer, a drive, or iCloud first.\n\n"
                @"Next, this app downloads Haint Blue and makes room for the installer (your files are untouched by this). "
                @"The erasing happens after the restart, once you confirm on the installer's screen.", notes]
       primary:@"Download and Make Room" secondary:@"Cancel"];
}

- (void)agreeChanged:(id)sender { self.primary.enabled = self.agree.state == NSControlStateValueOn; }

#pragma mark - Download

- (void)startDownload {
    self.isoPath = [[self cacheDir] stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"carrel-os-%@.iso", self.version]];
    [self show:StageDownloading title:@"Downloading Haint Blue…" body:@"Starting the download." primary:nil secondary:@"Cancel"];
    self.bar.doubleValue = 0;
    if ([[NSFileManager defaultManager] fileExistsAtPath:self.isoPath]) { [self verify]; return; }
    // First the download link, from haintblue.app; then the image itself.
    NSString *api = [NSBundle mainBundle].infoDictionary[@"CarrelImageAPI"] ?: kImageAPI;
    NSURLComponents *q = [NSURLComponents componentsWithString:api];
    q.queryItems = @[[NSURLQueryItem queryItemWithName:@"v" value:self.version]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:q.URL
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    NSURLSessionDataTask *ask = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.stage != StageDownloading) return;          // cancelled meanwhile
            if (err) { [self fail:[NSString stringWithFormat:@"Couldn't reach haintblue.app: %@ Check the internet connection and try again.", err.localizedDescription]]; return; }
            NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
            id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            NSDictionary *d = [json isKindOfClass:[NSDictionary class]] ? json : nil;
            id link = d[@"url"], words = d[@"error"];
            NSURL *url = [link isKindOfClass:[NSString class]] ? [NSURL URLWithString:link] : nil;
            if (code != 200 || ![url.scheme isEqualToString:@"https"]) {
                NSString *why = [words isKindOfClass:[NSString class]] && [words length] ? words
                    : [NSString stringWithFormat:@"haintblue.app didn't give a download link (error %ld). Try again in a little while.", (long)code];
                [self fail:why]; return;
            }
            self.session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration]
                                                         delegate:self delegateQueue:[NSOperationQueue mainQueue]];
            self.task = [self.session downloadTaskWithURL:url];
            [self.task resume];
        });
    }];
    [ask resume];
}

- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)w
 totalBytesWritten:(int64_t)done totalBytesExpectedToWrite:(int64_t)total {
    if (total <= 0) return;
    self.bar.doubleValue = (double)done / total;
    self.body.stringValue = [NSString stringWithFormat:@"%.0f%%  ·  %.0f of %.0f MB\n\nYou can keep using this Mac meanwhile.",
                             100.0 * done / total, done / 1048576.0, total / 1048576.0];
}

- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)loc {
    NSHTTPURLResponse *r = (NSHTTPURLResponse *)t.response;
    if (r.statusCode != 200) { [self fail:[NSString stringWithFormat:@"The download didn't work (error %ld).", (long)r.statusCode]]; return; }
    [[NSFileManager defaultManager] removeItemAtPath:self.isoPath error:nil];
    NSError *e = nil;
    if (![[NSFileManager defaultManager] moveItemAtURL:loc toURL:[NSURL fileURLWithPath:self.isoPath] error:&e]) {
        [self fail:[NSString stringWithFormat:@"Couldn't save the download: %@", e.localizedDescription]]; return;
    }
    [self verify];
}

- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    if (e && e.code != NSURLErrorCancelled)
        [self fail:[NSString stringWithFormat:@"The download stopped: %@ Check the internet connection and try again.", e.localizedDescription]];
}

- (void)verify {
    [self show:StageVerifying title:@"Checking the download…" body:@"Making sure the installer arrived complete and unchanged."
       primary:nil secondary:@"Cancel"];
    NSString *path = self.isoPath, *want = self.isoSHA.lowercaseString;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *got = [AppDelegate sha256:path];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.stage != StageVerifying) return;
            if (![got isEqual:want]) {
                [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
                [self fail:@"The download was damaged (its fingerprint didn't match), so it was deleted. Try again."];
                return;
            }
            [self prepare];
        });
    });
}

+ (NSString *)sha256:(NSString *)path {
    NSFileHandle *f = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!f) return @"";
    CC_SHA256_CTX ctx; CC_SHA256_Init(&ctx);
    while (true) {
        @autoreleasepool {
            NSData *chunk = [f readDataOfLength:8 * 1024 * 1024];
            if (chunk.length == 0) break;
            CC_SHA256_Update(&ctx, chunk.bytes, (CC_LONG)chunk.length);
        }
    }
    unsigned char md[CC_SHA256_DIGEST_LENGTH]; CC_SHA256_Final(md, &ctx);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", md[i]];
    return hex;
}

#pragma mark - Make room (administrator)

- (NSString *)q:(NSString *)s {   // AppleScript "quoted form"
    return [NSString stringWithFormat:@"'%@'", [s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

- (void)prepare {
    [self show:StagePreparing title:@"Making room for the installer…"
          body:@"Type this Mac's password when asked.\n\nThis shrinks macOS a little and copies the Haint Blue installer "
               @"into the space. It takes a few minutes; your files aren't touched."
       primary:nil secondary:nil];
    NSString *cmd = [NSString stringWithFormat:@"/bin/bash %@ prepare %@ %@ 2>&1",
                     [self q:[self helper]], [self q:self.isoPath], [self q:[self payload]]];
    NSString *script = [NSString stringWithFormat:
        // Making room can take a while (macOS checks the drive), so no 2-minute AppleScript timeout;
        // and keep the helper's line breaks as they are.
        @"with timeout of 7200 seconds\n"
        @"do shell script \"%@\" with prompt \"Install Haint Blue needs your password to make room for the installer.\" with administrator privileges without altering line endings\n"
        @"end timeout",
        [[cmd stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""]];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int status = 0;
        NSString *out = [self run:@"/usr/bin/osascript" args:@[@"-e", script] status:&status];
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *text = [out stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
            // Keep what happened, for support: ~/Library/Logs/Install Haint Blue.log
            NSString *logPath = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/Install Haint Blue.log"];
            [[NSString stringWithFormat:@"%@\n%@\n(exit %d)\n", [NSDate date], text, status]
                writeToFile:logPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            NSArray *lines = [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
                              componentsSeparatedByString:@"\n"];
            NSString *last = lines.lastObject ?: @"";
            if (status == 0 && [last isEqual:@"ok"]) { [self done]; return; }
            if ([out containsString:@"User canceled"] || [out containsString:@"-128"]) { [self judge]; return; }
            NSString *why = nil;
            for (NSString *l in lines) if ([l hasPrefix:@"error: "]) why = [l substringFromIndex:7];
            if (!why && [text containsString:@"-1712"]) why = @"macOS took too long to answer.";
            if (!why) why = [NSString stringWithFormat:@"the helper stopped early (last message: %@)", last];
            [self fail:[NSString stringWithFormat:@"Couldn't make room for the installer: %@\n\nNothing was erased.", why]];
        });
    });
}

- (void)done {
    [self show:StageDone title:@"Ready. One restart to go"
          body:@"  1.  Click Restart Now (save anything open first).\n"
               @"  2.  Right away, press and hold the Option (⌥) key until icons for the startup disks appear.\n"
               @"  3.  Click the one named EFI Boot, then the arrow under it.\n"
               @"  4.  Press Enter on \"Erase this Mac and install Haint Blue\", then press E on the next screen to confirm.\n\n"
               @"Haint Blue installs by itself (10–20 minutes) and restarts into its welcome screen. "
               @"Changed your mind? Just restart normally: macOS is still here until step 4."
       primary:@"Restart Now" secondary:@"Later"];
}

- (void)fail:(NSString *)why {
    [self.task cancel];
    [self show:StageError title:@"Something went wrong" body:why primary:@"Try Again" secondary:@"Quit"];
}

#pragma mark - Buttons

- (void)primaryClicked:(id)sender {
    switch (self.stage) {
        case StageWelcome: case StageProblem: [self runCheck]; break;
        case StageWarning: case StageError: [self startDownload]; break;
        case StageDone: {
            int st = 0;
            [self run:@"/usr/bin/osascript" args:@[@"-e", @"tell application \"System Events\" to restart"] status:&st];
            if (st != 0) self.body.stringValue = [self.body.stringValue stringByAppendingString:
                @"\n\n(This app wasn't allowed to restart the Mac. Use the Apple menu → Restart instead.)"];
            break;
        }
        default: break;
    }
}

- (void)secondaryClicked:(id)sender {
    if (self.stage == StageWarning) { [self welcome]; return; }
    [self.task cancel];
    [NSApp terminate:nil];
}

#pragma mark - Running things

- (NSString *)run:(NSString *)tool args:(NSArray *)args status:(int *)status {
    NSTask *t = [[NSTask alloc] init];
    t.launchPath = tool; t.arguments = args;
    NSPipe *p = [NSPipe pipe];
    t.standardOutput = p; t.standardError = p;
    @try { [t launch]; } @catch (NSException *e) { if (status) *status = -1; return e.reason ?: @""; }
    NSData *data = [p.fileHandleForReading readDataToEndOfFile];
    [t waitUntilExit];
    if (status) *status = t.terminationStatus;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

#pragma mark - App

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    NSDictionary *info = [NSBundle mainBundle].infoDictionary;
    self.version = info[@"CarrelVersion"] ?: @"?";
    self.isoSHA = info[@"CarrelISOSHA256"] ?: @"";
    NSArray *args = [NSProcessInfo processInfo].arguments;
    self.selftest = [args containsObject:@"--selftest"];
    NSUInteger i = [args indexOfObject:@"--screenshots"];
    if (i != NSNotFound && i + 1 < args.count) self.shotsDir = args[i + 1];
    [self buildWindow];
    if (self.shotsDir) { [self screenshots]; return; }
    if (self.selftest) { [self runCheck]; return; }
    [self welcome];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a { return YES; }

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        // A minimal menu, so ⌘Q works.
        NSMenu *bar = [[NSMenu alloc] init];
        NSMenuItem *appItem = [[NSMenuItem alloc] init];
        [bar addItem:appItem];
        NSMenu *appMenu = [[NSMenu alloc] init];
        [appMenu addItemWithTitle:@"Quit Install Haint Blue" action:@selector(terminate:) keyEquivalent:@"q"];
        appItem.submenu = appMenu;
        app.mainMenu = bar;
        AppDelegate *d = [[AppDelegate alloc] init];
        app.delegate = d;
        [app run];
    }
    return 0;
}
