#include <fcntl.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <linux/fb.h>
int main(void) { struct fb_var_screeninfo v; int fd = open("/dev/fb0", O_RDWR);
  if (fd < 0 || ioctl(fd, FBIOGET_VSCREENINFO, &v)) return 1;
  printf("yoff %u  %ux%u virt %ux%u bpp %u  R %u/%u G %u/%u B %u/%u A %u/%u nonstd %u\n", v.yoffset, v.xres, v.yres, v.xres_virtual, v.yres_virtual,
    v.bits_per_pixel, v.red.offset, v.red.length, v.green.offset, v.green.length, v.blue.offset, v.blue.length, v.transp.offset, v.transp.length, v.nonstd);
  return 0; }
