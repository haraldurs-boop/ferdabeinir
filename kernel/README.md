# Kernel changes (GPL-2.0)

Base: [fuxi14/kernel_bq_yamcha](https://github.com/fuxi14/kernel_bq_yamcha) at commit `87d939b7`
(Linux 3.18.71, bq Aquaris U2 "yamcha").

- `ferdabeinir-kernel.patch`: all our changes against that commit (`git apply` it there):
  - build fixes for GCC 13 (assembler section flags, `uaccess.h`, `dtc` lexer, IPA trace headers,
    USB gadget headers that the tree was missing)
  - touch screen: `BTN_TOUCH` is reported in multi-touch slot mode (Goodix gt9xx), so touch works
  - WCNSS: retry of the Wi-Fi NV download; watchdog adjustments
  - config: TTL/HL netfilter targets, virtual HCI (Bluetooth bridge), crypto user API
- `config-yamcha-ferdabeinir`: the complete `.config` we build with.

Build (from the kernel tree, with `gcc-arm-linux-gnueabihf`):

```sh
cp config-yamcha-ferdabeinir .config
ARCH=arm make CC="arm-linux-gnueabihf-gcc -mfloat-abi=soft" CROSS_COMPILE=arm-linux-gnueabihf- \
     PYTHON=python3 HOSTCFLAGS=-fcommon KCFLAGS="-Wno-error -Wno-date-time" -j4 zImage modules
```

The Prima/Pronto Wi-Fi module (`drivers/staging/prima/wlan.ko`) must come from the same build: its
version string includes the kernel's git hash.

These files are licensed under the GNU General Public License version 2, like the Linux kernel.
