#include <errno.h>
#include <inttypes.h>
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int footprint(pid_t pid, uint64_t *bytes) {
  struct rusage_info_v4 info = {0};
  if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&info) != 0) {
    if (errno == ESRCH) return 0;
    perror("proc_pid_rusage");
    exit(1);
  }
  *bytes = info.ri_phys_footprint;
  return 1;
}

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  pid_t pid = atoi(argv[1]);
  if (pid <= 0) return 2;
  unsigned samples = 0, with_child = 0;
  uint64_t host, peak = 0, host_at_peak = 0;
  while (footprint(pid, &host)) {
    pid_t children[16] = {0};
    int count = proc_listchildpids(pid, children, sizeof(children));
    if (count < 0 || count >= 16) {
      fprintf(stderr, "Incomplete child process list\n");
      return 1;
    }
    uint64_t total = host;
    for (int i = 0; i < count; i++) {
      uint64_t child;
      if (children[i] > 0 && footprint(children[i], &child)) total += child;
    }
    samples++;
    if (total > host) with_child++;
    if (total > peak) {
      peak = total;
      host_at_peak = host;
    }
    usleep(10000);
  }
  printf("Samples %u, with child %u, peak bytes %" PRIu64
         " (host %" PRIu64 ", helpers %" PRIu64 ")\n",
         samples, with_child, peak, host_at_peak, peak - host_at_peak);
  return with_child == 0;
}
