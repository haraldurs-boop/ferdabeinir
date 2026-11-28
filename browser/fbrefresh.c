/* fbrefresh: keep the Qualcomm mdss framebuffer showing what Xorg draws. Xorg's fbdev driver only
 * writes into framebuffer memory; this panel shows new contents only after a pan/commit, so pan to
 * the first page ~15 times a second until killed. */
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <linux/fb.h>

int main(void)
{
    struct fb_var_screeninfo v;
    int fd = open("/dev/fb0", O_RDWR);
    if (fd < 0 || ioctl(fd, FBIOGET_VSCREENINFO, &v)) { perror("fb0"); return 1; }
    v.yoffset = 0;
    for (;;) { ioctl(fd, FBIOPAN_DISPLAY, &v); usleep(66000); }
}
