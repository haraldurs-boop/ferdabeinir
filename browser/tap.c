/* tap X Y [ms]: inject one finger tap into the touch screen (/dev/input/event1) for testing screens. */
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/time.h>
#include <linux/input.h>
static int fd;
static void ev(int t, int c, int v) { struct input_event e; memset(&e, 0, sizeof e); e.type = t; e.code = c; e.value = v; if (write(fd, &e, sizeof e) < 0) _exit(1); }
int main(int argc, char **argv) {
    if (argc < 3) return 2;
    int x = atoi(argv[1]), y = atoi(argv[2]), ms = argc > 3 ? atoi(argv[3]) : 80;
    fd = open("/dev/input/event1", O_WRONLY); if (fd < 0) return 1;
    ev(EV_ABS, ABS_MT_SLOT, 0); ev(EV_ABS, ABS_MT_TRACKING_ID, 4242);
    ev(EV_ABS, ABS_MT_POSITION_X, x); ev(EV_ABS, ABS_MT_POSITION_Y, y); ev(EV_ABS, ABS_MT_TOUCH_MAJOR, 8);
    ev(EV_KEY, BTN_TOUCH, 1); ev(EV_ABS, ABS_X, x); ev(EV_ABS, ABS_Y, y); ev(EV_SYN, SYN_REPORT, 0);
    usleep(ms * 1000);
    ev(EV_ABS, ABS_MT_TRACKING_ID, -1); ev(EV_KEY, BTN_TOUCH, 0); ev(EV_SYN, SYN_REPORT, 0);
    return 0;
}
