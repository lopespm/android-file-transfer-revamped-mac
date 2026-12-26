#define libusb_control_transfer test_control_transfer
#define libusb_bulk_transfer test_bulk_transfer
#define libusb_interrupt_transfer test_interrupt_transfer
#include "libusb1-glue.c"
#include <assert.h>

int LIBMTP_debug = 0;
void data_dump_ascii(FILE *f, void *buf, uint32_t n, uint32_t boundary) {}
static unsigned int last_timeout;
static int device_busy;
static int keep_sending;

int test_control_transfer(libusb_device_handle *handle, uint8_t request_type,
                         uint8_t request, uint16_t value, uint16_t index,
                         unsigned char *data, uint16_t length, unsigned int timeout) {
  last_timeout = timeout;
  if (device_busy && request == 0x67) {
    memset(data, 0, length);
    data[2] = PTP_RC_DeviceBusy & 0xff;
    data[3] = PTP_RC_DeviceBusy >> 8;
    return length;
  }
  return LIBUSB_ERROR_TIMEOUT;
}
int test_bulk_transfer(libusb_device_handle *handle, unsigned char endpoint,
                       unsigned char *data, int length, int *transferred, unsigned int timeout) {
  *transferred = keep_sending ? length : 0;
  return keep_sending ? LIBUSB_SUCCESS : LIBUSB_ERROR_TIMEOUT;
}
int test_interrupt_transfer(libusb_device_handle *handle, unsigned char endpoint,
                       unsigned char *data, int length, int *transferred, unsigned int timeout) {
  *transferred = 0;
  return LIBUSB_ERROR_TIMEOUT;
}

int main(void) {
  PTP_USB usb = {0};
  PTPParams params = {0};
  params.data = &usb;
  params.cancelreq_func = ptp_usb_control_cancel_request;
  params.devstatreq_func = ptp_usb_control_device_status_request;
  const int timeouts[] = {60000, 20000, 300, 0};
  for (int i = 0; i < 4; i++) {
    usb.timeout = timeouts[i];
    ptp_usb_control_cancel_request(&params, 1);
    assert(last_timeout > 0 && last_timeout <= 1000);
    ptp_usb_control_device_status_request(&params);
    assert(last_timeout > 0 && last_timeout <= 1000);
  }
  for (int mode = 0; mode < 2; mode++) {
    usb.timeout = 60000;
    usb.callback_active = 1;
    device_busy = mode == 0;
    keep_sending = mode == 1;
    struct timespec start, finish;
    clock_gettime(CLOCK_MONOTONIC, &start);
    assert(ptp_read_cancel_func(&params, 1) == PTP_ERROR_CANCEL);
    clock_gettime(CLOCK_MONOTONIC, &finish);
    double elapsed = finish.tv_sec - start.tv_sec + (finish.tv_nsec - start.tv_nsec) / 1e9;
    assert(elapsed < 3.0);
    assert(usb.timeout == 60000 && usb.callback_active == 1);
    printf("Native cancellation checks passed (%s cleanup %.2fs).\n",
           device_busy ? "busy device" : "continuous data", elapsed);
  }
}
