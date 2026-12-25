# Additional permission under GNU GPL version 3 section 7

SMK is licensed under the GNU General Public License version 3 (see `LICENSE`).
The copyright holders of SMK grant the following additional permission under
section 7 of that licence.

If you modify SMK, or any covered work, by linking or combining it with a
Vendor Component (or a modified version of one), containing parts covered by
the terms of that Vendor Component's own licence, the licensors of SMK grant you
additional permission to convey the resulting work.

"Vendor Component" means a library, driver, Bluetooth stack or radio firmware
that the maker of a chip or module distributes, or licenses for use with its
hardware, and that is needed to run SMK on that hardware. At the time of
writing these are:

- BTstack, as licensed by Raspberry Pi Ltd for use with its products
  (pico-sdk `src/rp2_common/pico_btstack/LICENSE.RP`);
- the CYW43 driver and the CYW43439 firmware it loads (pico-sdk
  `lib/cyw43-driver`, `LICENSE.RP`);
- Espressif's binary libraries shipped in ESP-IDF (Bluetooth controller, PHY
  and others);
- Nordic Semiconductor's SoftDevice Controller and MPSL (sdk-nrfxlib);
- STMicroelectronics' CPU2 wireless-coprocessor firmware for STM32WB.

This permission grants no right in a Vendor Component itself: each stays under
its own licence, and you must follow it. In particular it grants no right to
use BTstack under BlueKitchen GmbH's own licence, which does not allow
commercial use; a build containing BTstack may be sold only where another
grant, such as Raspberry Pi's, covers it.

If you modify SMK, you may extend this permission to your version, but you are
not obliged to. If you do not wish to, delete this file from your version.
