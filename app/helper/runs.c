/* runs.c — 以 init 拉起服务的等价方式启动程序：
   降权到指定 uid/gid、补上补充组、写 /proc/self/attr/exec 换到目标域，
   再 exec 服务。用于"root 迟到"场景：init 不认识 rc 服务时，
   直接 exec 会跑在 ksu 域里，dms 注册服务被拒就 SIGABRT。
   用法: runs UID:GID 组1,组2,... 上下文 程序 [参数...] */
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

static int die(const char *what) {
    fprintf(stderr, "runs: %s 失败: %s\n", what, strerror(errno));
    return 126;
}

int main(int argc, char **argv) {
    if (argc < 5) {
        fprintf(stderr, "用法: runs UID:GID 组1,组2 上下文 程序 [参数...]\n");
        return 2;
    }
    uid_t uid = (uid_t)strtoul(argv[1], 0, 10);
    gid_t gid = uid;
    char *colon = strchr(argv[1], ':');
    if (colon) gid = (gid_t)strtoul(colon + 1, 0, 10);

    gid_t gids[16];
    int n = 0;
    for (char *p = strtok(argv[2], ","); p && n < 16; p = strtok(NULL, ","))
        gids[n++] = (gid_t)strtoul(p, 0, 10);
    if (setgroups(n, gids)) return die("setgroups");
    if (setgid(gid)) return die("setgid");
    if (setuid(uid)) return die("setuid");

    int fd = open("/proc/self/attr/exec", O_WRONLY);
    if (fd < 0) return die("打开 attr/exec");
    if (write(fd, argv[3], strlen(argv[3])) < 0) return die("setexeccon");
    close(fd);

    execv(argv[4], &argv[4]);
    return die("execv");
}
