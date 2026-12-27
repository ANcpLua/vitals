// Vitals Sketch: takes the right mouse button while Sketch is on, and nothing else.
//
// macOS gives a mouse button only to a program that may control the whole Mac (since 27.3: "Bypass System
// Protections"). Vitals starts other programs, and those could use a right of its own. So this one has the
// right instead. It starts nothing, takes no arguments, reads no commands and never sees a key: it connects to
// Vitals, says where the right button drags, and ends when Vitals closes the connection.
//
// The right belongs to this exact binary, since the signature is ad hoc. Any change here needs it anew.
#include <ApplicationServices/ApplicationServices.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pwd.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

// A press is a stroke once it is dragged further than this, and otherwise the right click it was.
static const double slack = 3.0;

enum step { PASS, HOLD, BEGIN, EXTEND, END, CLICK };
enum phase { IDLE, HELD, DRAWING };
struct gesture { enum phase phase; CGPoint start; };

static enum step press(struct gesture *g, CGPoint at) {
    g->phase = HELD;
    g->start = at;
    return HOLD;
}

static enum step drag(struct gesture *g, CGPoint at) {
    if (g->phase == IDLE) return PASS;   // the button went down before Sketch was on
    if (g->phase == DRAWING) return EXTEND;
    if (hypot(at.x - g->start.x, at.y - g->start.y) <= slack) return HOLD;
    g->phase = DRAWING;
    return BEGIN;
}

static enum step release(struct gesture *g) {
    enum phase was = g->phase;
    g->phase = IDLE;
    return was == IDLE ? PASS : was == HELD ? CLICK : END;
}

#ifdef CHECK
int main(void) {
    struct gesture g = { IDLE, { 0, 0 } };
    CGPoint a = { 100, 100 }, near = { 102, 101 }, far = { 110, 100 };
    int good = drag(&g, far) == PASS && release(&g) == PASS
        && press(&g, a) == HOLD && drag(&g, near) == HOLD && release(&g) == CLICK
        && press(&g, a) == HOLD && drag(&g, far) == BEGIN && drag(&g, a) == EXTEND && release(&g) == END
        && release(&g) == PASS;
    puts(good ? "ok    sketch mouse: a drag is a stroke, a short right click goes on to the app"
              : "FAIL  sketch mouse: a press became the wrong thing");
    return good ? 0 : 1;
}
#else

// What Vitals reads: three doubles each time, the kind and the place from the top left of the main display.
enum kind { NO_RIGHT, READY, STROKE_BEGINS, STROKE_GOES_ON, STROKE_ENDS };

static int vitals;
static CFMachPortRef tap;
static struct gesture gesture;
static CGEventRef held;
static CGPoint sent;
static bool leaving;

// Ends the program, and the tap with it. A press that is still down is seen through to its release first, so
// that a short right click arrives whole. Should no release come, the alarm ends the program.
static void leave(void) {
    if (gesture.phase == IDLE) {
        CFRunLoopStop(CFRunLoopGetMain());
    } else if (!leaving) {
        leaving = true;
        alarm(5);
    }
}

// A Vitals that no longer reads must not cost anybody the mouse for long.
static void tell(enum kind kind, CGPoint at) {
    double record[3] = { (double)kind, at.x, at.y };
    if (!leaving && write(vitals, record, sizeof record) != (ssize_t)sizeof record) leave();
}

static CGEventRef take(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *unused) {
    (void)unused;
    // macOS switches off a tap that answers too late, and the apps get the events meanwhile. What this program
    // then thinks of the button is out of date, so nothing is kept or given again until the next press.
    if (!CGEventTapIsEnabled(tap) || type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (release(&gesture) == END) tell(STROKE_ENDS, sent);
        if (leaving) leave();
        CGEventTapEnable(tap, true);
        return event;
    }
    CGPoint at = CGEventGetLocation(event);
    enum step step = PASS;
    if (type == kCGEventRightMouseDown) {
        if (held) CFRelease(held);
        held = CGEventCreateCopy(event);
        step = press(&gesture, at);
    } else if (type == kCGEventRightMouseDragged) {
        step = drag(&gesture, at);
    } else if (type == kCGEventRightMouseUp) {
        step = release(&gesture);
        if (leaving) leave();
    }
    switch (step) {
        case PASS: return event;
        case HOLD: return NULL;
        case BEGIN:
            tell(STROKE_BEGINS, gesture.start);
            tell(STROKE_GOES_ON, sent = at);
            return NULL;
        case EXTEND:
            // A mouse may report 8,000 times a second. A step below a point is not worth telling.
            if (hypot(at.x - sent.x, at.y - sent.y) >= 1) tell(STROKE_GOES_ON, sent = at);
            return NULL;
        case END: tell(STROKE_ENDS, at); return NULL;
        case CLICK:
            // The press that was held back goes on now, just before its release.
            if (held) {
                CGEventSetTimestamp(held, CGEventGetTimestamp(event));
                CGEventTapPostEvent(proxy, held);
            }
            return event;
    }
    return event;
}

static void vitals_spoke(void *source) {
    char ignored[64];
    ssize_t count = read(vitals, ignored, sizeof ignored);
    if (count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR)) {
        dispatch_source_cancel((dispatch_source_t)source);
        leave();
    }
}

int main(void) {
    signal(SIGPIPE, SIG_IGN);
    struct passwd *user = getpwuid(getuid());
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    int length = user ? snprintf(address.sun_path, sizeof address.sun_path,
                                 "%s/Library/Application Support/Vitals/sketch.sock", user->pw_dir) : -1;
    if (length < 0 || (size_t)length >= sizeof address.sun_path) return 1;
    vitals = socket(AF_UNIX, SOCK_STREAM, 0);
    if (vitals < 0 || connect(vitals, (struct sockaddr *)&address, sizeof address) != 0) return 1;
    fcntl(vitals, F_SETFL, O_NONBLOCK);
    int room = 64 * 1024;   // a few seconds of drawing, for a Vitals that is busy for a moment
    setsockopt(vitals, SOL_SOCKET, SO_SNDBUF, &room, sizeof room);

    CGEventMask mask = CGEventMaskBit(kCGEventRightMouseDown) | CGEventMaskBit(kCGEventRightMouseDragged)
        | CGEventMaskBit(kCGEventRightMouseUp);
    tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, take, NULL);
    if (!tap) {
        CGRequestPostEventAccess();   // so that macOS lists the program among those that asked
        tell(NO_RIGHT, CGPointZero);
        return 0;
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(NULL, tap, 0), kCFRunLoopCommonModes);
    dispatch_source_t closed = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)vitals, 0, dispatch_get_main_queue());
    dispatch_set_context(closed, closed);
    dispatch_source_set_event_handler_f(closed, vitals_spoke);
    dispatch_resume(closed);
    tell(READY, CGPointZero);
    CFRunLoopRun();
    return 0;
}
#endif
