/* What the mac-apps worker asks of macOS, for Mac_native. dune compiles this as Objective-C with ARC on macOS.
 * Every function reads its arguments before it lets go of the runtime, and none raises: the caller gets the
 * answer of macOS as a value. */

#ifdef __APPLE__

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <ImageIO/ImageIO.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <dlfcn.h>
#include <stdbool.h>
#include <time.h>
#include <unistd.h>

#include <caml/alloc.h>
#include <caml/custom.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/signals.h>

/* -- What holds a reference of macOS. -- */

#define Ref_val(v) (*((CFTypeRef *)Data_custom_val(v)))

static void ref_finalize(value v) {
  if (Ref_val(v)) CFRelease(Ref_val(v));
}

static struct custom_operations ref_operations = {
  "masc.mac_ref",
  ref_finalize,
  custom_compare_default,
  custom_hash_default,
  custom_serialize_default,
  custom_deserialize_default,
  custom_compare_ext_default,
  custom_fixed_length_default,
};

/* Takes over a reference that the caller holds. */
static value ml_ref(CFTypeRef held) {
  value v = caml_alloc_custom(&ref_operations, sizeof(CFTypeRef), 0, 1);
  Ref_val(v) = held;
  return v;
}

/* -- Between the two languages. -- */

/* The name of a file can come with its letters taken apart, and so can the title of its window. A Keeper writes them
 * whole, and compares. */
static value ml_text(NSString *text) {
  NSData *bytes = [text.precomposedStringWithCanonicalMapping dataUsingEncoding:NSUTF8StringEncoding
                                                           allowLossyConversion:YES];
  return caml_alloc_initialized_string(bytes.length, bytes.length ? bytes.bytes : "");
}

static NSString *ns_text(value text) {
  NSString *found = [[NSString alloc] initWithBytes:String_val(text)
                                             length:caml_string_length(text)
                                           encoding:NSUTF8StringEncoding];
  return found ? found : @"";
}

static value ml_block(value content, int tag) {
  CAMLparam1(content);
  CAMLlocal1(block);
  block = caml_alloc_small(1, tag);
  Field(block, 0) = content;
  CAMLreturn(block);
}

static value ml_ok(value content) { return ml_block(content, 0); }
static value ml_error(value why) { return ml_block(why, 1); }

static value ml_said(NSString *why) { return ml_error(ml_text(why)); }

/* A record whose fields are all floats. */
static value ml_floats(int count, const double *numbers) {
  value record = caml_alloc(count * Double_wosize, Double_array_tag);
  for (int i = 0; i < count; i++) Store_double_flat_field(record, i, numbers[i]);
  return record;
}

static CGPoint point_of(value v) { return CGPointMake(Double_flat_field(v, 0), Double_flat_field(v, 1)); }

static CGRect rect_of(value v) {
  return CGRectMake(Double_flat_field(v, 0), Double_flat_field(v, 1), Double_flat_field(v, 2), Double_flat_field(v, 3));
}

/* What macOS answers later, on a thread of its own. */
static bool came(dispatch_semaphore_t answer, int seconds) {
  return dispatch_semaphore_wait(answer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)seconds * NSEC_PER_SEC)) == 0;
}

enum { launch_seconds = 30, capture_seconds = 10 };

/* -- This process. -- */

CAMLprim value masc_mac_start(value seconds) {
  float longest = (float)Double_val(seconds);
  caml_enter_blocking_section();
  /* ScreenCaptureKit ends a process that never spoke to the window server. */
  CGMainDisplayID();
  AXUIElementRef every_app = AXUIElementCreateSystemWide();
  AXUIElementSetMessagingTimeout(every_app, longest);
  CFRelease(every_app);
  caml_leave_blocking_section();
  return Val_true;
}

CAMLprim value masc_mac_may_record(value unit) {
  caml_enter_blocking_section();
  bool may = CGPreflightScreenCaptureAccess();
  caml_leave_blocking_section();
  return Val_bool(may);
}

CAMLprim value masc_mac_may_control(value unit) {
  caml_enter_blocking_section();
  bool may = AXIsProcessTrusted() && CGPreflightPostEventAccess();
  caml_leave_blocking_section();
  return Val_bool(may);
}

/* macOS keeps a permission for the app that a process was started in, not for the process. It has no published
 * call that names that app. */
CAMLprim value masc_mac_holder(value unit) {
  CAMLparam1(unit);
  CAMLlocal1(name);
  @autoreleasepool {
    caml_enter_blocking_section();
    pid_t (*responsible)(pid_t) = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
    pid_t pid = responsible ? responsible(getpid()) : 0;
    NSString *called = pid > 0 ? [NSRunningApplication runningApplicationWithProcessIdentifier:pid].localizedName : nil;
    caml_leave_blocking_section();
    if (called) {
      name = ml_text(called);
      name = caml_alloc_some(name);
    } else {
      name = Val_none;
    }
  }
  CAMLreturn(name);
}

/* Mac_port.screen */
enum { awake, asleep, locked };

CAMLprim value masc_mac_screen(value unit) {
  int state = awake;
  caml_enter_blocking_section();
  @autoreleasepool {
    NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
    if ([session[@"CGSSessionScreenIsLocked"] boolValue]) state = locked;
    else if (CGDisplayIsAsleep(CGMainDisplayID())) state = asleep;
  }
  caml_leave_blocking_section();
  return Val_int(state);
}

/* -- Displays, apps and windows. -- */

enum { most_displays = 16 };

static value ml_frame(CGRect frame) {
  return ml_floats(4, (double[]){ frame.origin.x, frame.origin.y, frame.size.width, frame.size.height });
}

CAMLprim value masc_mac_displays(value unit) {
  CAMLparam1(unit);
  CAMLlocal2(all, one);
  CGDirectDisplayID displays[most_displays];
  uint32_t count = 0;
  caml_enter_blocking_section();
  if (CGGetActiveDisplayList(most_displays, displays, &count) != kCGErrorSuccess) count = 0;
  caml_leave_blocking_section();
  all = caml_alloc(count, 0);
  for (uint32_t i = 0; i < count; i++) {
    one = ml_frame(CGDisplayBounds(displays[i]));
    Store_field(all, i, one);
  }
  CAMLreturn(all);
}

static value ml_window(NSDictionary *window) {
  CAMLparam0();
  CAMLlocal2(one, content);
  CGRect bounds = CGRectZero;
  CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)window[(id)kCGWindowBounds], &bounds);
  bool seen = [window[(id)kCGWindowIsOnscreen] boolValue] && [window[(id)kCGWindowAlpha] doubleValue] > 0;
  NSString *app = window[(id)kCGWindowOwnerName], *title = window[(id)kCGWindowName];
  one = caml_alloc(7, 0);
  Store_field(one, 0, Val_long([window[(id)kCGWindowNumber] longValue]));
  Store_field(one, 1, Val_long([window[(id)kCGWindowOwnerPID] longValue]));
  Store_field(one, 2, Val_long([window[(id)kCGWindowLayer] longValue]));
  Store_field(one, 3, Val_bool(seen));
  content = ml_text(app ? app : @"");
  Store_field(one, 4, content);
  content = ml_text(title ? title : @"");
  Store_field(one, 5, content);
  content = ml_frame(bounds);
  Store_field(one, 6, content);
  CAMLreturn(one);
}

CAMLprim value masc_mac_windows(value on_screen_only) {
  CAMLparam1(on_screen_only);
  CAMLlocal2(all, one);
  @autoreleasepool {
    CGWindowListOption option = Bool_val(on_screen_only) ? kCGWindowListOptionOnScreenOnly : kCGWindowListOptionAll;
    caml_enter_blocking_section();
    NSArray<NSDictionary *> *found =
      CFBridgingRelease(CGWindowListCopyWindowInfo(option | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    caml_leave_blocking_section();
    all = caml_alloc(found.count, 0);
    for (NSUInteger i = 0; i < found.count; i++) {
      one = ml_window(found[i]);
      Store_field(all, i, one);
    }
  }
  CAMLreturn(all);
}

/* CGWindowListCopyWindowInfo with a number tells only of a window that is on the screen. */
static NSDictionary *window_numbered(CGWindowID number) {
  const void *numbers[] = { (const void *)(uintptr_t)number };
  CFArrayRef wanted = CFArrayCreate(NULL, numbers, 1, NULL);
  NSArray<NSDictionary *> *found = CFBridgingRelease(CGWindowListCreateDescriptionFromArray(wanted));
  CFRelease(wanted);
  return found.firstObject;
}

CAMLprim value masc_mac_numbered(value number) {
  CAMLparam1(number);
  CAMLlocal1(window);
  @autoreleasepool {
    CGWindowID wanted = (CGWindowID)Long_val(number);
    caml_enter_blocking_section();
    NSDictionary *found = window_numbered(wanted);
    caml_leave_blocking_section();
    if (found) {
      window = ml_window(found);
      window = caml_alloc_some(window);
    } else {
      window = Val_none;
    }
  }
  CAMLreturn(window);
}

enum { every_kind_of_space = 7 };

static value ml_numbers(NSArray<NSNumber *> *numbers) {
  value all = caml_alloc(numbers.count, 0);
  for (NSUInteger i = 0; i < numbers.count; i++) Store_field(all, i, Val_long(numbers[i].longValue));
  return all;
}

/* A window that its app has closed and keeps is in no space, nor is that of a tab behind another one. No published
 * call tells them from a window in another space. */
CAMLprim value masc_mac_spaces_of(value number) {
  CAMLparam1(number);
  CAMLlocal1(spaces);
  int (*connection)(void) = dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
  CFArrayRef (*spaces_of)(int, int, CFArrayRef) = dlsym(RTLD_DEFAULT, "CGSCopySpacesForWindows");
  spaces = Val_none;
  @autoreleasepool {
    NSArray *window = @[ @(Long_val(number)) ];
    if (connection && spaces_of) {
      caml_enter_blocking_section();
      NSArray<NSNumber *> *found =
        CFBridgingRelease(spaces_of(connection(), every_kind_of_space, (__bridge CFArrayRef)window));
      caml_leave_blocking_section();
      if (found) {
        spaces = ml_numbers(found);
        spaces = caml_alloc_some(spaces);
      }
    }
  }
  CAMLreturn(spaces);
}

/* No published call says this either. */
CAMLprim value masc_mac_spaces_shown(value unit) {
  CAMLparam1(unit);
  CAMLlocal1(spaces);
  int (*connection)(void) = dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
  CFArrayRef (*displays_and_spaces)(int) = dlsym(RTLD_DEFAULT, "CGSCopyManagedDisplaySpaces");
  @autoreleasepool {
    NSMutableArray<NSNumber *> *shown = [NSMutableArray array];
    if (connection && displays_and_spaces) {
      caml_enter_blocking_section();
      NSArray<NSDictionary<NSString *, NSDictionary *> *> *displays =
        CFBridgingRelease(displays_and_spaces(connection()));
      caml_leave_blocking_section();
      for (NSDictionary<NSString *, NSDictionary *> *display in displays) {
        NSNumber *space = display[@"Current Space"][@"id64"];
        if (space) [shown addObject:space];
      }
    }
    spaces = ml_numbers(shown);
  }
  CAMLreturn(spaces);
}

/* 0 when macOS does not say. NSWorkspace hears of a change on a run loop, which this program has none of. The Process
 * Manager is asked anew each time, though its header calls it old. The accessibility API knows it, too, unless the app
 * in front hangs. */
CAMLprim value masc_mac_app_in_front(value unit) {
  OSErr (*front)(ProcessSerialNumber *) = dlsym(RTLD_DEFAULT, "GetFrontProcess");
  OSStatus (*pid_of)(const ProcessSerialNumber *, pid_t *) = dlsym(RTLD_DEFAULT, "GetProcessPID");
  ProcessSerialNumber number = { 0, 0 };
  pid_t pid = 0;
  caml_enter_blocking_section();
  if (!front || !pid_of || front(&number) != noErr || pid_of(&number, &pid) != noErr) {
    AXUIElementRef every_app = AXUIElementCreateSystemWide();
    CFTypeRef app = NULL;
    pid = 0;
    if (AXUIElementCopyAttributeValue(every_app, kAXFocusedApplicationAttribute, &app) == kAXErrorSuccess && app) {
      AXUIElementGetPid(app, &pid);
      CFRelease(app);
    }
    CFRelease(every_app);
  }
  caml_leave_blocking_section();
  return Val_int(pid);
}

CAMLprim value masc_mac_hides_what_is_typed(value unit) { return Val_bool(IsSecureEventInputEnabled()); }

CAMLprim value masc_mac_go_to_app(value app) {
  OSStatus (*number_of)(pid_t, ProcessSerialNumber *) = dlsym(RTLD_DEFAULT, "GetProcessForPID");
  OSStatus (*to_the_front)(const ProcessSerialNumber *, OptionBits) =
    dlsym(RTLD_DEFAULT, "SetFrontProcessWithOptions");
  ProcessSerialNumber number = { 0, 0 };
  pid_t pid = Int_val(app);
  OSStatus status = unimpErr;
  caml_enter_blocking_section();
  if (number_of && to_the_front) {
    status = number_of(pid, &number);
    if (status == noErr) status = to_the_front(&number, kSetFrontProcessCausedByUser);
  }
  caml_leave_blocking_section();
  return Val_int(status);
}

/* The Dock gets this while fingers swipe from one space to the next. CGEventTypes.h has no name for it. */
enum { swipe_for_the_dock = 30 };

/* Of the hardware alone. What this program sends does not count, because of where it goes in: see deliver. */
static const CGEventSourceStateID by_hand = kCGEventSourceStateHIDSystemState;

static double seconds_since(CGEventSourceStateID counted, size_t count, const CGEventType *ways) {
  CFTimeInterval last = INFINITY;
  for (size_t way = 0; way < count; way++) last = MIN(last, CGEventSourceSecondsSinceLastEventType(counted, ways[way]));
  return last;
}

static double uptime(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }

/* What programs send into the session counts there a moment later, also that of this one, which was sent then. */
static const CGEventType of_a_program[] = { kCGEventLeftMouseDown, kCGEventKeyDown };
static _Atomic double last_sent[] = { -INFINITY, -INFINITY };
static const double longest_on_its_way = 0.1;

static void note_as_sent(CGEventRef event) {
  for (size_t way = 0; way < sizeof of_a_program / sizeof *of_a_program; way++)
    if (CGEventGetType(event) == of_a_program[way]) last_sent[way] = uptime();
}

/* In this order nothing that this program sends meanwhile passes for something of another one. */
static double seconds_since_another_program(void) {
  CFTimeInterval last = INFINITY;
  for (size_t way = 0; way < sizeof of_a_program / sizeof *of_a_program; way++) {
    const double now = uptime();
    const CFTimeInterval ago = seconds_since(kCGEventSourceStateCombinedSessionState, 1, &of_a_program[way]);
    if (ago + longest_on_its_way < now - last_sent[way]) last = MIN(last, ago);
  }
  return last;
}

CAMLprim value masc_mac_last_used(value unit) {
  static const CGEventType of_the_mouse[] = { kCGEventLeftMouseDown, kCGEventLeftMouseUp, swipe_for_the_dock };
  static const CGEventType of_the_keys[] = { kCGEventKeyDown, kCGEventFlagsChanged };
  const double ago[] = { seconds_since(by_hand, sizeof of_the_mouse / sizeof *of_the_mouse, of_the_mouse),
                         seconds_since(by_hand, sizeof of_the_keys / sizeof *of_the_keys, of_the_keys),
                         seconds_since_another_program() };
  return ml_floats(3, ago);
}

CAMLprim value masc_mac_holds_a_shortcut(value unit) {
  const CGEventFlags for_shortcuts = kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate | kCGEventFlagMaskControl;
  return Val_bool(CGEventSourceFlagsState(by_hand) & for_shortcuts);
}

CAMLprim value masc_mac_brings_up_what_is_pressed(value unit) {
  if (@available(macOS 27, *)) return Val_false;
  return Val_true;
}

CAMLprim value masc_mac_program(value pid) {
  CAMLparam1(pid);
  CAMLlocal3(program, bundle, path);
  @autoreleasepool {
    pid_t wanted = Int_val(pid);
    caml_enter_blocking_section();
    NSRunningApplication *found = [NSRunningApplication runningApplicationWithProcessIdentifier:wanted];
    NSString *known_as = found.bundleIdentifier, *at = found.bundleURL.path;
    caml_leave_blocking_section();
    if (found) {
      bundle = ml_text(known_as ? known_as : @"");
      path = ml_text(at ? at : @"");
      program = caml_alloc_small(2, 0);
      Field(program, 0) = bundle;
      Field(program, 1) = path;
      program = caml_alloc_some(program);
    } else {
      program = Val_none;
    }
  }
  CAMLreturn(program);
}

/* The Finder is in no folder for apps. */
static NSString *const with_the_finder = @"/System/Library/CoreServices";

/* The apps in this folder, and in the folders that some makers keep there for theirs. */
static void add_apps(NSMutableArray<NSArray<NSString *> *> *found, NSString *folder, bool and_below) {
  NSFileManager *files = NSFileManager.defaultManager;
  for (NSString *name in [files contentsOfDirectoryAtPath:folder error:nil]) {
    NSString *path = [folder stringByAppendingPathComponent:name];
    if ([name.pathExtension isEqualToString:@"app"]) {
      NSString *shown = [files displayNameAtPath:path];
      if ([shown.pathExtension isEqualToString:@"app"]) shown = shown.stringByDeletingPathExtension;
      [found addObject:@[ shown, name.stringByDeletingPathExtension, path ]];
    } else if (and_below) {
      add_apps(found, path, false);
    }
  }
}

/* As the Finder shows them and as the disk names them. One can be there twice, once through a link. */
CAMLprim value masc_mac_installed(value unit) {
  CAMLparam1(unit);
  CAMLlocal3(all, one, content);
  @autoreleasepool {
    NSMutableArray<NSArray<NSString *> *> *found = [NSMutableArray array];
    caml_enter_blocking_section();
    for (NSString *folder in NSSearchPathForDirectoriesInDomains(NSAllApplicationsDirectory, NSAllDomainsMask, YES))
      add_apps(found, folder, true);
    add_apps(found, with_the_finder, true);
    caml_leave_blocking_section();
    all = caml_alloc(found.count, 0);
    for (NSUInteger i = 0; i < found.count; i++) {
      one = caml_alloc(3, 0);
      for (int field = 0; field < 3; field++) {
        content = ml_text(found[i][field]);
        Store_field(one, field, content);
      }
      Store_field(all, i, one);
    }
  }
  CAMLreturn(all);
}

CAMLprim value masc_mac_with_bundle(value bundle) {
  CAMLparam1(bundle);
  CAMLlocal1(path);
  @autoreleasepool {
    NSString *wanted = ns_text(bundle);
    caml_enter_blocking_section();
    NSString *at = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:wanted].path;
    caml_leave_blocking_section();
    if (at) {
      path = ml_text(at);
      path = caml_alloc_some(path);
    } else {
      path = Val_none;
    }
  }
  CAMLreturn(path);
}

CAMLprim value masc_mac_launch(value app, value file) {
  CAMLparam2(app, file);
  CAMLlocal1(result);
  @autoreleasepool {
    NSURL *program = [NSURL fileURLWithPath:ns_text(app)];
    NSURL *document = Is_some(file) ? [NSURL fileURLWithPath:ns_text(Some_val(file))] : nil;
    NSWorkspaceOpenConfiguration *how = [NSWorkspaceOpenConfiguration configuration];
    how.activates = NO;
    how.addsToRecentItems = NO;
    __block pid_t pid = 0;
    __block NSString *why = nil;
    dispatch_semaphore_t answer = dispatch_semaphore_create(0);
    void (^up)(NSRunningApplication *, NSError *) = ^(NSRunningApplication *running, NSError *error) {
      pid = running ? running.processIdentifier : 0;
      why = error.localizedDescription;
      dispatch_semaphore_signal(answer);
    };
    caml_enter_blocking_section();
    if (document)
      [NSWorkspace.sharedWorkspace openURLs:@[ document ] withApplicationAtURL:program configuration:how completionHandler:up];
    else
      [NSWorkspace.sharedWorkspace openApplicationAtURL:program configuration:how completionHandler:up];
    bool answered = came(answer, launch_seconds);
    caml_leave_blocking_section();
    if (!answered) result = ml_said(@"macOS did not say in time whether the app started");
    else if (pid > 0) result = ml_ok(Val_int(pid));
    else result = ml_said(why ? why : @"macOS did not start the app");
  }
  CAMLreturn(result);
}

/* -- Pictures. -- */

/* A sheet or a popover is a window of its own that hangs on the one below it. macOS draws both when it takes the
 * windows on a display, and then it counts from the corner of that display. What is not on the display has to be taken
 * from the window alone, which shows nothing that hangs on it, and is counted from the corner of the window. In
 * another space macOS refuses to take the two together, so there each is taken alone. */
@interface MascLens : NSObject
@property(nonatomic) CGWindowID window;
@property(nonatomic) CGRect display; /* Empty for a window that is not on the screen. */
@property(nonatomic, strong) SCContentFilter *alone;
@property(nonatomic, strong) SCContentFilter *on_display; /* nil for a window that is not on the screen. */
@property(atomic, copy) NSDictionary<NSNumber *, SCContentFilter *> *hanging; /* By their numbers, each alone. */
@end

@implementation MascLens
@end

/* Where this window is, and the display with the most of it. No when it has closed. */
static bool whereabouts(CGWindowID number, CGRect *window, CGRect *display) {
  *window = *display = CGRectZero;
  NSDictionary *it = window_numbered(number);
  if (!it) return false;
  CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)it[(id)kCGWindowBounds], window);
  if (![it[(id)kCGWindowIsOnscreen] boolValue]) return true;
  CGDirectDisplayID displays[most_displays];
  uint32_t count = 0;
  if (CGGetDisplaysWithRect(*window, most_displays, displays, &count) != kCGErrorSuccess) return true;
  double most = 0;
  for (uint32_t i = 0; i < count; i++) {
    CGRect bounds = CGDisplayBounds(displays[i]), there = CGRectIntersection(bounds, *window);
    double area = CGRectIsNull(there) ? 0 : there.size.width * there.size.height;
    if (area > most) {
      most = area;
      *display = bounds;
    }
  }
  return true;
}

/* All windows that macOS takes pictures of, or nil. */
static SCShareableContent *shareable(NSString **why) {
  __block SCShareableContent *shown = nil;
  __block NSString *refused = nil;
  dispatch_semaphore_t answer = dispatch_semaphore_create(0);
  [SCShareableContent getShareableContentExcludingDesktopWindows:YES
                                             onScreenWindowsOnly:NO
                                               completionHandler:^(SCShareableContent *content, NSError *error) {
    shown = content;
    refused = error.localizedDescription;
    dispatch_semaphore_signal(answer);
  }];
  if (!came(answer, capture_seconds)) {
    *why = @"macOS did not list the windows in time";
    return nil;
  }
  if (!shown) *why = refused ? refused : @"macOS did not list the windows";
  return shown;
}

static MascLens *new_lens(CGWindowID number, SCShareableContent *content) {
  CGRect frame, display;
  if (!whereabouts(number, &frame, &display)) return nil;
  for (SCWindow *window in content.windows) {
    if (window.windowID != number) continue;
    MascLens *lens = [[MascLens alloc] init];
    lens.window = number;
    lens.display = display;
    lens.alone = [[SCContentFilter alloc] initWithDesktopIndependentWindow:window];
    for (SCDisplay *one in content.displays)
      if (CGRectEqualToRect(CGDisplayBounds(one.displayID), display))
        lens.on_display = [[SCContentFilter alloc] initWithDisplay:one includingWindows:@[ window ]];
    return lens;
  }
  return nil;
}

CAMLprim value masc_mac_lens(value number) {
  CAMLparam1(number);
  CAMLlocal1(result);
  @autoreleasepool {
    CGWindowID wanted = (CGWindowID)Long_val(number);
    NSString *why = nil;
    caml_enter_blocking_section();
    SCShareableContent *shown = shareable(&why);
    MascLens *lens = shown ? new_lens(wanted, shown) : nil;
    caml_leave_blocking_section();
    if (lens) result = ml_ok(ml_ref(CFBridgingRetain(lens)));
    else result = ml_said(why ? why : @"macOS has no picture of this window");
  }
  CAMLreturn(result);
}

/* Why this lens no longer serves, or nil. Another one can. */
static NSString *outdated(MascLens *lens, CGRect *window) {
  CGRect display;
  if (!whereabouts(lens.window, window, &display)) return @"the window has closed";
  return CGRectEqualToRect(display, lens.display) ? nil : @"the window has gone to another display";
}

CAMLprim value masc_mac_sharpness(value lens) {
  CAMLparam1(lens);
  CAMLlocal1(result);
  @autoreleasepool {
    MascLens *it = (__bridge MascLens *)Ref_val(lens);
    CGRect window;
    caml_enter_blocking_section();
    NSString *why = outdated(it, &window);
    double pixels = (it.on_display ? it.on_display : it.alone).pointPixelScale;
    caml_leave_blocking_section();
    result = why ? ml_said(why) : ml_ok(caml_copy_double(pixels));
  }
  CAMLreturn(result);
}

typedef void (^taken)(CGImageRef image, NSError *error);

/* Lays what macOS takes on its place in the picture, which counts from the top left. The place has the size that it
 * should have, whatever size macOS drew it in: a place in the picture is a place in the window. */
static bool lay(CGContextRef sheet, CGRect place, void (^take)(taken), NSString **why) {
  __block id image = nil;
  __block NSString *refused = nil;
  dispatch_semaphore_t answer = dispatch_semaphore_create(0);
  @try {
    take(^(CGImageRef found, NSError *error) {
      image = (__bridge id)found;
      refused = error.localizedDescription;
      dispatch_semaphore_signal(answer);
    });
  } @catch (NSException *exception) {
    refused = exception.reason;
    dispatch_semaphore_signal(answer);
  }
  if (!came(answer, capture_seconds)) {
    *why = @"macOS did not take the picture in time";
    return false;
  }
  if (!image) {
    *why = refused ? refused : @"macOS took no picture";
    return false;
  }
  /* A sheet counts from the bottom. */
  place.origin.y = CGBitmapContextGetHeight(sheet) - CGRectGetMaxY(place);
  CGContextDrawImage(sheet, place, (__bridge CGImageRef)image);
  return true;
}

/* macOS draws nothing larger than it is on the screen. It leaves the rest of a larger picture black, so the sheet
 * does the enlarging. */
static size_t pixels(double wanted, double points, SCContentFilter *filter) {
  return MAX(1, lround(MIN(wanted, points * filter.pointPixelScale)));
}

static bool lay_part(CGContextRef sheet, CGRect place, SCContentFilter *filter, CGRect part, bool with_what_hangs_on_it,
                     NSString **why) {
  SCScreenshotConfiguration *how = [[SCScreenshotConfiguration alloc] init];
  how.sourceRect = part;
  how.width = pixels(place.size.width, part.size.width, filter);
  how.height = pixels(place.size.height, part.size.height, filter);
  how.showsCursor = NO;
  how.ignoreShadows = YES;
  how.ignoreClipping = YES;
  how.includeChildWindows = with_what_hangs_on_it;
  how.dynamicRange = SCScreenshotDynamicRangeSDR;
  return lay(sheet, place, ^(taken answer) {
    [SCScreenshotManager captureScreenshotWithFilter:filter
                                       configuration:how
                                   completionHandler:^(SCScreenshotOutput *output, NSError *error) {
      answer(output.sdrImage, error);
    }];
  }, why);
}

/* The whole of a window that hangs on another one. The newer call gives the other one for it. */
static bool lay_alone(CGContextRef sheet, CGRect place, SCContentFilter *filter, CGSize size, NSString **why) {
  SCStreamConfiguration *how = [[SCStreamConfiguration alloc] init];
  how.width = pixels(place.size.width, size.width, filter);
  how.height = pixels(place.size.height, size.height, filter);
  how.showsCursor = NO;
  how.ignoreShadowsSingleWindow = YES;
  how.includeChildWindows = NO;
  return lay(sheet, place, ^(taken answer) {
    [SCScreenshotManager captureImageWithFilter:filter configuration:how completionHandler:answer];
  }, why);
}

/* Where [it] is in a picture of [there]. */
static CGRect place_in(CGRect there, CGRect it, double across, double down) {
  return CGRectMake((it.origin.x - there.origin.x) * across, (it.origin.y - there.origin.y) * down,
                    it.size.width * across, it.size.height * down);
}

/* From the front to the back, without the window itself. No published call names them. */
static NSArray<NSNumber *> *what_hangs_on(CGWindowID window) {
  int (*connection)(void) = dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
  CFArrayRef (*together)(int, CGWindowID) = dlsym(RTLD_DEFAULT, "SLSCopyAssociatedWindows");
  NSArray<NSNumber *> *all = connection && together ? CFBridgingRelease(together(connection(), window)) : nil;
  NSUInteger itself = all ? [all indexOfObject:@(window)] : NSNotFound;
  return itself == NSNotFound ? @[] : [all subarrayWithRange:NSMakeRange(0, itself)];
}

static NSDictionary<NSNumber *, SCContentFilter *> *each_alone(NSArray<NSNumber *> *numbers, SCShareableContent *content) {
  NSMutableDictionary<NSNumber *, SCContentFilter *> *filters = [NSMutableDictionary dictionary];
  for (SCWindow *window in content.windows)
    if ([numbers containsObject:@(window.windowID)])
      filters[@(window.windowID)] = [[SCContentFilter alloc] initWithDesktopIndependentWindow:window];
  return filters;
}

/* Over the picture of this part of the screen, which has their window. */
static bool lay_what_hangs(CGContextRef sheet, MascLens *lens, CGRect there, double across, double down, NSString **why) {
  NSArray<NSNumber *> *numbers = what_hangs_on(lens.window);
  for (NSNumber *number in numbers.reverseObjectEnumerator) {
    CGRect frame, display;
    if (!whereabouts(number.unsignedIntValue, &frame, &display) || !CGRectIntersectsRect(frame, there)) continue;
    /* A sheet comes and goes while the lens of its window serves. */
    if (!lens.hanging[number]) {
      SCShareableContent *content = shareable(why);
      if (!content) return false;
      lens.hanging = each_alone(numbers, content);
    }
    /* An app can keep a window out of all pictures, and then macOS does not list it. */
    SCContentFilter *alone = lens.hanging[number];
    if (alone && !lay_alone(sheet, place_in(there, frame, across, down), alone, frame.size, why)) return false;
  }
  return true;
}

static NSData *png_of(CGContextRef sheet) {
  CGImageRef image = CGBitmapContextCreateImage(sheet);
  if (!image) return nil;
  NSMutableData *bytes = [NSMutableData data];
  CGImageDestinationRef file = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)bytes, CFSTR("public.png"), 1, NULL);
  bool written = false;
  if (file) {
    CGImageDestinationAddImage(file, image, NULL);
    written = CGImageDestinationFinalize(file);
    CFRelease(file);
  }
  CGImageRelease(image);
  return written ? bytes : nil;
}

/* This part of a window as a PNG, or as a byte of grey for each pixel. */
static NSData *picture_of(MascLens *lens, CGRect part, size_t wide, size_t high, bool png, NSString **why) {
  CGRect window;
  if ((*why = outdated(lens, &window))) return nil;
  NSMutableData *greys = png ? nil : [NSMutableData dataWithLength:wide * high];
  CGColorSpaceRef colours = png ? CGColorSpaceCreateWithName(kCGColorSpaceSRGB) : CGColorSpaceCreateDeviceGray();
  CGContextRef sheet = CGBitmapContextCreate(greys.mutableBytes, wide, high, 8, png ? 0 : wide, colours,
                                             (CGBitmapInfo)(png ? kCGImageAlphaNoneSkipLast : kCGImageAlphaNone));
  CGColorSpaceRelease(colours);
  if (!sheet) {
    *why = @"macOS has no room for the picture";
    return nil;
  }
  CGContextSetInterpolationQuality(sheet, kCGInterpolationHigh);
  CGRect there = CGRectOffset(part, window.origin.x, window.origin.y);
  CGRect on_display = lens.on_display ? CGRectIntersection(there, lens.display) : CGRectNull;
  double across = wide / there.size.width, down = high / there.size.height;
  bool laid = CGRectEqualToRect(on_display, there)
              || lay_part(sheet, CGRectMake(0, 0, wide, high), lens.alone, part, false, why);
  if (laid && !lens.on_display) laid = lay_what_hangs(sheet, lens, there, across, down, why);
  if (laid && !CGRectIsEmpty(on_display))
    laid = lay_part(sheet, place_in(there, on_display, across, down), lens.on_display,
                    CGRectOffset(on_display, -lens.display.origin.x, -lens.display.origin.y), true, why);
  NSData *bytes = !laid ? nil : png ? png_of(sheet) : greys;
  CGContextRelease(sheet);
  return bytes;
}

CAMLprim value masc_mac_shoot(value lens, value part, value width, value height, value as_png) {
  CAMLparam5(lens, part, width, height, as_png);
  CAMLlocal1(result);
  @autoreleasepool {
    MascLens *it = (__bridge MascLens *)Ref_val(lens);
    CGRect wanted = rect_of(part);
    size_t wide = Long_val(width), high = Long_val(height);
    bool png = Bool_val(as_png);
    NSString *why = nil;
    caml_enter_blocking_section();
    NSData *bytes = picture_of(it, wanted, wide, high, png, &why);
    caml_leave_blocking_section();
    if (bytes) result = ml_ok(caml_alloc_initialized_string(bytes.length, bytes.bytes));
    else result = ml_said(why ? why : @"macOS took no picture");
  }
  CAMLreturn(result);
}

/* -- Elements. -- */

#define Element_val(v) ((AXUIElementRef)Ref_val(v))

/* The constructors of Mac_port.value in their order: those without content, then those with. */
enum { nothing = 0, unread = 1 };
enum { text = 0, number, flag, element, many, place, extent, span };

static value ml_value(CFTypeRef it) {
  CAMLparam0();
  CAMLlocal2(result, content);
  CFTypeID kind = it ? CFGetTypeID(it) : CFNullGetTypeID();
  result = Val_int(unread);
  if (kind == CFNullGetTypeID()) {
    result = Val_int(nothing);
  } else if (kind == CFStringGetTypeID()) {
    content = ml_text((__bridge NSString *)it);
    result = ml_block(content, text);
  } else if (kind == CFAttributedStringGetTypeID()) {
    content = ml_text([(__bridge NSAttributedString *)it string]);
    result = ml_block(content, text);
  } else if (kind == CFURLGetTypeID()) {
    content = ml_text([(__bridge NSURL *)it absoluteString]);
    result = ml_block(content, text);
  } else if (kind == CFBooleanGetTypeID()) {
    result = ml_block(Val_bool(CFBooleanGetValue(it)), flag);
  } else if (kind == CFNumberGetTypeID()) {
    double read = 0;
    CFNumberGetValue(it, kCFNumberDoubleType, &read);
    content = caml_copy_double(read);
    result = ml_block(content, number);
  } else if (kind == AXUIElementGetTypeID()) {
    content = ml_ref(CFRetain(it));
    result = ml_block(content, element);
  } else if (kind == CFArrayGetTypeID()) {
    CFIndex count = CFArrayGetCount(it);
    content = caml_alloc(count, 0);
    for (CFIndex i = 0; i < count; i++) {
      result = ml_value(CFArrayGetValueAtIndex(it, i));
      Store_field(content, i, result);
    }
    result = ml_block(content, many);
  } else if (kind == AXValueGetTypeID()) {
    CGPoint at;
    CGSize size;
    CFRange range;
    AXError missing;
    switch (AXValueGetType(it)) {
    case kAXValueTypeCGPoint:
      AXValueGetValue(it, kAXValueTypeCGPoint, &at);
      content = ml_floats(2, (double[]){ at.x, at.y });
      result = ml_block(content, place);
      break;
    case kAXValueTypeCGSize:
      AXValueGetValue(it, kAXValueTypeCGSize, &size);
      content = ml_floats(2, (double[]){ size.width, size.height });
      result = ml_block(content, extent);
      break;
    case kAXValueTypeCFRange:
      AXValueGetValue(it, kAXValueTypeCFRange, &range);
      result = caml_alloc(2, span);
      Store_field(result, 0, Val_long(range.location));
      Store_field(result, 1, Val_long(range.length));
      break;
    case kAXValueTypeAXError:
      AXValueGetValue(it, kAXValueTypeAXError, &missing);
      if (missing == kAXErrorNoValue || missing == kAXErrorAttributeUnsupported) result = Val_int(nothing);
      break;
    default:
      break;
    }
  }
  CAMLreturn(result);
}

static value ml_answer(AXError error, value content) {
  return error == kAXErrorSuccess ? ml_ok(content) : ml_error(Val_int(error));
}

CAMLprim value masc_mac_same(value one, value other) { return Val_bool(CFEqual(Ref_val(one), Ref_val(other))); }

/* 30 bits, which fit an OCaml integer everywhere and stay positive. */
CAMLprim value masc_mac_hash(value one) { return Val_long(CFHash(Ref_val(one)) & 0x3fffffff); }

CAMLprim value masc_mac_app(value pid) { return ml_ref(AXUIElementCreateApplication(Int_val(pid))); }

/* In the order of the names. When a page of Safari has the keyboard, the app itself knows no more than that, and the
   page, another process, knows the field. The call for one value goes on to the field, and the one for several has
   nothing to tell:
   https://github.com/WebKit/WebKit/blob/safari-7626-branch/Source/WebKit/UIProcess/mac/WebViewImpl.mm#L4365 */
static NSArray *answers_of(AXUIElementRef asked, NSArray<NSString *> *names, AXError *error) {
  if (names.count != 1) {
    CFArrayRef all = NULL;
    *error = AXUIElementCopyMultipleAttributeValues(asked, (__bridge CFArrayRef)names, 0, &all);
    return CFBridgingRelease(all);
  }
  CFTypeRef found = NULL;
  *error = AXUIElementCopyAttributeValue(asked, (__bridge CFStringRef)names[0], &found);
  id it = CFBridgingRelease(found);
  if (*error == kAXErrorNoValue || *error == kAXErrorAttributeUnsupported) *error = kAXErrorSuccess;
  return @[ it ?: NSNull.null ];
}

CAMLprim value masc_mac_read(value of, value names) {
  CAMLparam2(of, names);
  CAMLlocal2(found, one);
  AXError error;
  @autoreleasepool {
    NSMutableArray<NSString *> *wanted = [NSMutableArray array];
    for (mlsize_t i = 0; i < Wosize_val(names); i++) [wanted addObject:ns_text(Field(names, i))];
    AXUIElementRef asked = Element_val(of);
    caml_enter_blocking_section();
    NSArray *all = answers_of(asked, wanted, &error);
    caml_leave_blocking_section();
    found = caml_alloc(all.count, 0);
    for (NSUInteger i = 0; i < all.count; i++) {
      one = ml_value((__bridge CFTypeRef)all[i]);
      Store_field(found, i, one);
    }
  }
  CAMLreturn(ml_answer(error, found));
}

/* Something of a part of a text. */
static AXError ask_of_a_part(value of, CFStringRef what, value from, value length, CFTypeRef *found) {
  AXUIElementRef asked = Element_val(of);
  CFRange range = CFRangeMake(Long_val(from), Long_val(length));
  AXValueRef part = AXValueCreate(kAXValueTypeCFRange, &range);
  caml_enter_blocking_section();
  AXError error = AXUIElementCopyParameterizedAttributeValue(asked, what, part, found);
  caml_leave_blocking_section();
  CFRelease(part);
  return error;
}

CAMLprim value masc_mac_text_in(value of, value from, value length) {
  CAMLparam3(of, from, length);
  CAMLlocal1(found);
  AXError error;
  @autoreleasepool {
    CFTypeRef text_there = NULL;
    error = ask_of_a_part(of, kAXStringForRangeParameterizedAttribute, from, length, &text_there);
    id held = CFBridgingRelease(text_there);
    found = ml_text([held isKindOfClass:NSString.class] ? held : @"");
  }
  CAMLreturn(ml_answer(error, found));
}

CAMLprim value masc_mac_place_of_text(value of, value from, value length) {
  CAMLparam3(of, from, length);
  CAMLlocal1(found);
  CFTypeRef there = NULL;
  CGRect place = CGRectZero;
  AXError error = ask_of_a_part(of, kAXBoundsForRangeParameterizedAttribute, from, length, &there);
  bool is_a_place =
    there && CFGetTypeID(there) == AXValueGetTypeID() && AXValueGetValue(there, kAXValueTypeCGRect, &place);
  if (there) CFRelease(there);
  if (error == kAXErrorSuccess && !is_a_place) error = kAXErrorNoValue;
  found = ml_frame(place);
  CAMLreturn(ml_answer(error, found));
}

CAMLprim value masc_mac_actions(value of) {
  CAMLparam1(of);
  CAMLlocal2(found, one);
  AXError error;
  @autoreleasepool {
    AXUIElementRef asked = Element_val(of);
    CFArrayRef names = NULL;
    caml_enter_blocking_section();
    error = AXUIElementCopyActionNames(asked, &names);
    caml_leave_blocking_section();
    NSArray<NSString *> *all = CFBridgingRelease(names);
    found = caml_alloc(all.count, 0);
    for (NSUInteger i = 0; i < all.count; i++) {
      one = ml_text(all[i]);
      Store_field(found, i, one);
    }
  }
  CAMLreturn(ml_answer(error, found));
}

CAMLprim value masc_mac_perform(value of, value action) {
  CAMLparam2(of, action);
  AXError error;
  @autoreleasepool {
    AXUIElementRef asked = Element_val(of);
    NSString *name = ns_text(action);
    caml_enter_blocking_section();
    error = AXUIElementPerformAction(asked, (__bridge CFStringRef)name);
    caml_leave_blocking_section();
  }
  CAMLreturn(Val_int(error));
}

CAMLprim value masc_mac_may_write(value of, value attribute) {
  CAMLparam2(of, attribute);
  Boolean may = false;
  @autoreleasepool {
    AXUIElementRef asked = Element_val(of);
    NSString *name = ns_text(attribute);
    caml_enter_blocking_section();
    if (AXUIElementIsAttributeSettable(asked, (__bridge CFStringRef)name, &may) != kAXErrorSuccess) may = false;
    caml_leave_blocking_section();
  }
  CAMLreturn(Val_bool(may));
}

/* Text, a number, a flag and a span of characters: all that the worker writes. */
static CFTypeRef cf_value(value v) {
  if (Is_long(v)) return NULL;
  switch (Tag_val(v)) {
  case text: return CFBridgingRetain(ns_text(Field(v, 0)));
  case number: return CFBridgingRetain(@(Double_val(Field(v, 0))));
  case flag: return CFRetain(Bool_val(Field(v, 0)) ? kCFBooleanTrue : kCFBooleanFalse);
  case span: {
    CFRange range = CFRangeMake(Long_val(Field(v, 0)), Long_val(Field(v, 1)));
    return AXValueCreate(kAXValueTypeCFRange, &range);
  }
  default: return NULL;
  }
}

CAMLprim value masc_mac_write(value of, value attribute, value content) {
  CAMLparam3(of, attribute, content);
  AXError error = kAXErrorIllegalArgument;
  @autoreleasepool {
    AXUIElementRef asked = Element_val(of);
    NSString *name = ns_text(attribute);
    CFTypeRef written = cf_value(content);
    if (written) {
      caml_enter_blocking_section();
      error = AXUIElementSetAttributeValue(asked, (__bridge CFStringRef)name, written);
      caml_leave_blocking_section();
      CFRelease(written);
    }
  }
  CAMLreturn(Val_int(error));
}

CAMLprim value masc_mac_under(value app, value at) {
  CAMLparam2(app, at);
  CAMLlocal1(found);
  AXUIElementRef asked = Element_val(app), there = NULL;
  CGPoint spot = point_of(at);
  caml_enter_blocking_section();
  AXError error = AXUIElementCopyElementAtPosition(asked, spot.x, spot.y, &there);
  caml_leave_blocking_section();
  if (error == kAXErrorSuccess && there) CAMLreturn(ml_ok(ml_ref(there)));
  CAMLreturn(ml_error(Val_int(error == kAXErrorSuccess ? kAXErrorNoValue : error)));
}

/* 0 when macOS does not say. */
CAMLprim value masc_mac_taker(value at) {
  CGPoint spot = point_of(at);
  pid_t pid = 0;
  AXUIElementRef every_app = AXUIElementCreateSystemWide(), there = NULL;
  caml_enter_blocking_section();
  if (AXUIElementCopyElementAtPosition(every_app, spot.x, spot.y, &there) == kAXErrorSuccess && there)
    AXUIElementGetPid(there, &pid);
  caml_leave_blocking_section();
  if (there) CFRelease(there);
  CFRelease(every_app);
  return Val_int(pid);
}

/* 0 when macOS does not say. The call is not published, and every window manager uses it. */
CAMLprim value masc_mac_window_of(value of) {
  CAMLparam1(of);
  AXError (*window_of)(AXUIElementRef, CGWindowID *) = dlsym(RTLD_DEFAULT, "_AXUIElementGetWindow");
  CGWindowID found = 0;
  if (window_of) {
    AXUIElementRef asked = Element_val(of);
    caml_enter_blocking_section();
    if (window_of(asked, &found) != kAXErrorSuccess) found = 0;
    caml_leave_blocking_section();
  }
  CAMLreturn(Val_long(found));
}

/* -- Input. -- */

/* The names of this event are in NSEvent.h. An app that gets one takes itself for the app in front, and its windows
 * can have the keyboard. macOS sends the same when somebody clicks on the app, and changes what is in front besides. */
CAMLprim value masc_mac_tell_active(value pid, value window, value active) {
  @autoreleasepool {
    pid_t app = Int_val(pid);
    NSEventSubtype news = Bool_val(active) ? NSEventSubtypeApplicationActivated : NSEventSubtypeApplicationDeactivated;
    NSEvent *event = [NSEvent otherEventWithType:NSEventTypeAppKitDefined
                                        location:NSZeroPoint
                                   modifierFlags:0
                                       timestamp:0
                                    windowNumber:Long_val(window)
                                         context:nil
                                         subtype:news
                                           data1:0
                                           data2:0];
    caml_enter_blocking_section();
    CGEventRef sent = event.CGEvent;
    if (sent) CGEventPostToPid(app, sent);
    caml_leave_blocking_section();
  }
  return Val_unit;
}

/* An app takes an event for the window whose number is in this field, and for the place in that window that the
 * event carries. CGEventTypes.h lists neither. An event with only the published fields reaches the app without a
 * window, and nothing in it reacts. */
enum { number_of_the_window = 51 };

typedef void (*place_in_window)(CGEventRef, CGPoint);

/* Fields of Mac_native.aim: pid (0 for whatever is in front), window, on_screen, in_window, flags. */
static bool deliver(CGEventRef event, value aim, bool has_a_place) {
  pid_t pid = Int_val(Field(aim, 0));
  CGEventSetFlags(event, (CGEventFlags)Long_val(Field(aim, 4)));
  bool may = true;
  if (pid != 0) {
    CGEventSetIntegerValueField(event, number_of_the_window, Long_val(Field(aim, 1)));
    if (has_a_place) {
      place_in_window place_it = dlsym(RTLD_DEFAULT, "CGEventSetWindowLocation");
      if (place_it) place_it(event, point_of(Field(aim, 3)));
      else may = false;
    }
  }
  caml_enter_blocking_section();
  /* What comes in at kCGHIDEventTap macOS counts among the events of the hardware, so masc_mac_last_used would take
   * it for something that somebody at this Mac does. */
  if (pid == 0) {
    note_as_sent(event);  /* It can count before CGEventPost is done. */
    CGEventPost(kCGSessionEventTap, event);
    note_as_sent(event);
  } else if (may) CGEventPostToPid(pid, event);
  caml_leave_blocking_section();
  CFRelease(event);
  return may;
}

/* Motions: 0 down, 1 up, 2 move, 3 drag. Buttons: 0 left, 1 right, 2 middle. */
CAMLprim value masc_mac_mouse(value aim, value motion, value button, value clicks) {
  static const CGEventType types[4][3] = {
    { kCGEventLeftMouseDown, kCGEventRightMouseDown, kCGEventOtherMouseDown },
    { kCGEventLeftMouseUp, kCGEventRightMouseUp, kCGEventOtherMouseUp },
    { kCGEventMouseMoved, kCGEventMouseMoved, kCGEventMouseMoved },
    { kCGEventLeftMouseDragged, kCGEventRightMouseDragged, kCGEventOtherMouseDragged },
  };
  CGEventRef event = CGEventCreateMouseEvent(NULL, types[Int_val(motion)][Int_val(button)], point_of(Field(aim, 2)),
                                             (CGMouseButton)Int_val(button));
  if (!event) return Val_false;
  CGEventSetIntegerValueField(event, kCGMouseEventClickState, Long_val(clicks));
  return Val_bool(deliver(event, aim, true));
}

/* The wheel counts the other way: up and left are positive. */
CAMLprim value masc_mac_wheel(value aim, value right, value down) {
  CGEventRef event = CGEventCreateScrollWheelEvent2(NULL, kCGScrollEventUnitPixel, 2, -Int_val(down), -Int_val(right), 0);
  if (!event) return Val_false;
  CGEventSetLocation(event, point_of(Field(aim, 2)));
  return Val_bool(deliver(event, aim, true));
}

/* The keys that write something are the first ones: kVK_ANSI_Grave is the last of them. */
enum { keys_that_write = 51, most_units = 4 };

static NSString *written_by(const UCKeyboardLayout *layout, int code, UInt32 held) {
  UInt32 no_dead_key = 0;
  UniChar units[most_units];
  UniCharCount count = 0;
  OSStatus trouble = UCKeyTranslate(layout, (UInt16)code, kUCKeyActionDown, held, LMGetKbdType(),
                                    kUCKeyTranslateNoDeadKeysMask, &no_dead_key, most_units, &count, units);
  return trouble == noErr ? [NSString stringWithCharacters:units length:count] : @"";
}

/* Records of Mac_port.writes. macOS answers this on the first thread only, and with the keyboard that was there when
 * the process asked first. */
CAMLprim value masc_mac_keyboard(value unit) {
  CAMLparam1(unit);
  CAMLlocal2(keys, key);
  @autoreleasepool {
    TISInputSourceRef keyboard = TISCopyCurrentKeyboardLayoutInputSource();
    CFDataRef data = keyboard ? TISGetInputSourceProperty(keyboard, kTISPropertyUnicodeKeyLayoutData) : NULL;
    const UCKeyboardLayout *layout = data ? (const UCKeyboardLayout *)CFDataGetBytePtr(data) : NULL;
    keys = layout ? caml_alloc(keys_that_write, 0) : Atom(0);
    for (int code = 0; layout && code < keys_that_write; code++) {
      key = caml_alloc(2, 0);
      Store_field(keys, code, key);
      Store_field(key, 0, ml_text(written_by(layout, code, 0)));
      Store_field(key, 1, ml_text(written_by(layout, code, cmdKey >> 8)));
    }
    if (keyboard) CFRelease(keyboard);
  }
  CAMLreturn(keys);
}

CAMLprim value masc_mac_key(value aim, value code, value written, value pressed) {
  bool sent = false;
  @autoreleasepool {
    NSString *characters = ns_text(written);
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)Int_val(code), Bool_val(pressed));
    if (event) {
      UniChar units[characters.length + 1];
      [characters getCharacters:units range:NSMakeRange(0, characters.length)];
      if (characters.length) CGEventKeyboardSetUnicodeString(event, characters.length, units);
      sent = deliver(event, aim, false);
    }
  }
  return Val_bool(sent);
}

CAMLprim value masc_mac_cursor(value unit) {
  caml_enter_blocking_section();
  CGEventRef now = CGEventCreate(NULL);
  CGPoint at = now ? CGEventGetLocation(now) : CGPointZero;
  if (now) CFRelease(now);
  caml_leave_blocking_section();
  return ml_floats(2, (double[]){ at.x, at.y });
}

CAMLprim value masc_mac_place_cursor(value at) {
  CGPoint spot = point_of(at);
  caml_enter_blocking_section();
  CGWarpMouseCursorPosition(spot);
  /* A warp holds the mouse still for a moment unless it is joined to the cursor again. */
  CGAssociateMouseAndMouseCursorPosition(true);
  caml_leave_blocking_section();
  return Val_unit;
}

#else

#include <caml/fail.h>
#include <caml/mlvalues.h>

/* Mac_native.start answers no here, and nothing else is called. */
CAMLprim value masc_mac_start(value seconds) { return Val_false; }

#define ONLY_ON_MACOS(name, ...) \
  CAMLprim value name(__VA_ARGS__) { caml_failwith(#name " is only for macOS"); }

ONLY_ON_MACOS(masc_mac_may_record, value a)
ONLY_ON_MACOS(masc_mac_may_control, value a)
ONLY_ON_MACOS(masc_mac_holder, value a)
ONLY_ON_MACOS(masc_mac_screen, value a)
ONLY_ON_MACOS(masc_mac_displays, value a)
ONLY_ON_MACOS(masc_mac_windows, value a)
ONLY_ON_MACOS(masc_mac_numbered, value a)
ONLY_ON_MACOS(masc_mac_spaces_of, value a)
ONLY_ON_MACOS(masc_mac_spaces_shown, value a)
ONLY_ON_MACOS(masc_mac_app_in_front, value a)
ONLY_ON_MACOS(masc_mac_hides_what_is_typed, value a)
ONLY_ON_MACOS(masc_mac_go_to_app, value a)
ONLY_ON_MACOS(masc_mac_last_used, value a)
ONLY_ON_MACOS(masc_mac_holds_a_shortcut, value a)
ONLY_ON_MACOS(masc_mac_brings_up_what_is_pressed, value a)
ONLY_ON_MACOS(masc_mac_program, value a)
ONLY_ON_MACOS(masc_mac_installed, value a)
ONLY_ON_MACOS(masc_mac_with_bundle, value a)
ONLY_ON_MACOS(masc_mac_launch, value a, value b)
ONLY_ON_MACOS(masc_mac_lens, value a)
ONLY_ON_MACOS(masc_mac_sharpness, value a)
ONLY_ON_MACOS(masc_mac_shoot, value a, value b, value c, value d, value e)
ONLY_ON_MACOS(masc_mac_same, value a, value b)
ONLY_ON_MACOS(masc_mac_hash, value a)
ONLY_ON_MACOS(masc_mac_app, value a)
ONLY_ON_MACOS(masc_mac_read, value a, value b)
ONLY_ON_MACOS(masc_mac_text_in, value a, value b, value c)
ONLY_ON_MACOS(masc_mac_place_of_text, value a, value b, value c)
ONLY_ON_MACOS(masc_mac_actions, value a)
ONLY_ON_MACOS(masc_mac_perform, value a, value b)
ONLY_ON_MACOS(masc_mac_may_write, value a, value b)
ONLY_ON_MACOS(masc_mac_write, value a, value b, value c)
ONLY_ON_MACOS(masc_mac_under, value a, value b)
ONLY_ON_MACOS(masc_mac_taker, value a)
ONLY_ON_MACOS(masc_mac_window_of, value a)
ONLY_ON_MACOS(masc_mac_tell_active, value a, value b, value c)
ONLY_ON_MACOS(masc_mac_mouse, value a, value b, value c, value d)
ONLY_ON_MACOS(masc_mac_wheel, value a, value b, value c)
ONLY_ON_MACOS(masc_mac_keyboard, value a)
ONLY_ON_MACOS(masc_mac_key, value a, value b, value c, value d)
ONLY_ON_MACOS(masc_mac_cursor, value a)
ONLY_ON_MACOS(masc_mac_place_cursor, value a)

#endif
