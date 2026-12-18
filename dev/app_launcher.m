/* Native bundle launcher. Personal data never comes from the build stage. */
#ifndef PCN_SESSION_HOST
#define PCN_SESSION_HOST 0
#endif
#if PCN_SESSION_HOST
#import <Foundation/Foundation.h>
#else
#import <AppKit/AppKit.h>
#import "launcher_ui.h"
#endif
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;
static volatile sig_atomic_t interrupted;
static pid_t clientPID=-1, serverPID=-1;
static int startupFD=-1;
#ifndef PCN_STARTUP_TIMEOUT_SECONDS
#define PCN_STARTUP_TIMEOUT_SECONDS 15.0
#endif

static void fail(NSString *message) {
    [NSException raise:@"PCNativeLaunchError" format:@"%@", message];
}
static void systemFail(NSString *operation) {
    int error=errno;
    fail([NSString stringWithFormat:@"%@: %s",operation,strerror(error)]);
}
static void signalStop(int sig) { interrupted=sig; }
static void sleepBriefly(void) {
    struct timespec duration={0,50000000};
    nanosleep(&duration,NULL);
}
static void validateRegular(NSString *path, BOOL owned) {
    struct stat st;
    if(lstat(path.fileSystemRepresentation,&st) || !S_ISREG(st.st_mode) ||
       st.st_nlink!=1 || (owned && st.st_uid!=geteuid()))
        fail([NSString stringWithFormat:@"Expected a regular private file: %@",path]);
}
static void ensureDirectory(NSString *path) {
    if([path isEqualToString:@"/"])return;
    ensureDirectory(path.stringByDeletingLastPathComponent);
    struct stat st;
    if(lstat(path.fileSystemRepresentation,&st)) {
        if(errno!=ENOENT || mkdir(path.fileSystemRepresentation,0700))systemFail(path);
        if(lstat(path.fileSystemRepresentation,&st))systemFail(path);
    }
    if(!S_ISDIR(st.st_mode))fail([NSString stringWithFormat:@"Directory must be real, without aliases: %@",path]);
}
static void userDirectory(NSString *path) {
    ensureDirectory(path);
    struct stat st;
    if(lstat(path.fileSystemRepresentation,&st) || st.st_uid!=geteuid())
        fail([NSString stringWithFormat:@"Directory belongs to another user: %@",path]);
}
static void writeAll(int fd,const void *data,size_t length) {
    const unsigned char *cursor=data;
    while(length) {
        ssize_t n=write(fd,cursor,length);
        if(n<0 && errno==EINTR)continue;
        if(n<=0)systemFail(@"Writing launcher data");
        cursor+=n;length-=(size_t)n;
    }
}
static void atomicData(NSData *data,NSString *path) {
    struct stat st;
    if(!lstat(path.fileSystemRepresentation,&st))validateRegular(path,YES);
    else if(errno!=ENOENT)systemFail(path);
    NSString *pattern=[path stringByAppendingString:@".XXXXXX"];
    char temporary[PATH_MAX];
    if(pattern.length>=sizeof temporary)fail(@"Path is too long");
    strlcpy(temporary,pattern.fileSystemRepresentation,sizeof temporary);
    int fd=mkstemp(temporary);
    if(fd<0)systemFail(path);
    @try {
        writeAll(fd,data.bytes,data.length);
        if(close(fd)){fd=-1;systemFail(path);}fd=-1;
        if(rename(temporary,path.fileSystemRepresentation))systemFail(path);
    } @finally {
        if(fd>=0)close(fd);
        unlink(temporary);
    }
}
static NSArray<NSString*> *languageTokens(void) {
    return @[@"EN-US",@"DE-DE",@"FR-FR",@"ES-ES",@"PL-PL",@"RU-RU",@"ZH-CN",@"ZH-TW"];
}
static NSString *normalizedLanguage(NSString *value) {
    NSString *language=value.uppercaseString;
    if(!language || ![languageTokens() containsObject:language])
        fail(@"Sprache muss EN-US, DE-DE, FR-FR, ES-ES, PL-PL, RU-RU, ZH-CN oder ZH-TW sein.");
    return language;
}
static NSString *storedLanguage(NSString *path) {
    struct stat st;
    if(lstat(path.fileSystemRepresentation,&st)) {
        if(errno==ENOENT)return nil;
        systemFail(path);
    }
    validateRegular(path,YES);
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);
    if(fd<0)systemFail(path);
    NSString *language=nil;
    @try {
        if(fstat(fd,&st))systemFail(path);
        if(!S_ISREG(st.st_mode) || st.st_uid!=geteuid() || st.st_nlink!=1 ||
           st.st_size<1 || st.st_size>64)
            fail([@"Ungültige private Sprachdatei: " stringByAppendingString:path]);
        char bytes[64];size_t length=0;
        for(;;) {
            if(length==sizeof bytes)fail(@"Die Sprachdatei ist zu lang.");
            ssize_t n=read(fd,bytes+length,sizeof bytes-length);
            if(n<0 && errno==EINTR)continue;
            if(n<0)systemFail(path);
            if(!n)break;
            length+=(size_t)n;
        }
        NSString *text=[[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
        language=normalizedLanguage([text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);
        if(close(fd)){fd=-1;systemFail(path);}fd=-1;
    } @finally {
        if(fd>=0)close(fd);
    }
    return language;
}
static void seedDefault(NSString *source,NSString *destination) {
    struct stat st;
    if(!lstat(destination.fileSystemRepresentation,&st)) {
        validateRegular(destination,YES);return;
    }
    if(errno!=ENOENT)systemFail(destination);
    validateRegular(source,NO);
    NSData *data=[NSData dataWithContentsOfFile:source];
    if(!data || data.length>65536)fail(@"Invalid bundled configuration default");
    /* O_EXCL never replaces a setting created concurrently or by an earlier run. */
    int fd=open(destination.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
    if(fd<0) {
        if(errno==EEXIST){validateRegular(destination,YES);return;}
        systemFail(destination);
    }
    @try {writeAll(fd,data.bytes,data.length);}
    @catch(NSException *error){close(fd);unlink(destination.fileSystemRepresentation);@throw;}
    if(close(fd))systemFail(destination);
}
static void initializeSessionLock(NSString *session) {
    NSString *path=[session stringByAppendingPathComponent:@"lock"];
    int directory=-1,fd=-1;
    @try {
        directory=open(session.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        if(directory<0)systemFail(session);
        struct stat parent,st;
        if(fstat(directory,&parent))systemFail(session);
        if(!S_ISDIR(parent.st_mode) || parent.st_uid!=geteuid() || (parent.st_mode&0777)!=0700) {
            errno=EPERM;systemFail(session);
        }
        fd=openat(directory,"lock",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
        if(fd<0)systemFail(path);
        if(fstat(fd,&st))systemFail(path);
        if(!S_ISREG(st.st_mode) || st.st_uid!=geteuid() || st.st_dev!=parent.st_dev ||
           st.st_nlink!=1 || st.st_size!=0 || (st.st_mode&0777)!=0600) {
            errno=EPERM;systemFail(path);
        }
        if(close(fd)){fd=-1;systemFail(path);}fd=-1;
        if(close(directory)){directory=-1;systemFail(session);}directory=-1;
    } @finally {
        if(fd>=0)close(fd);
        if(directory>=0)close(directory);
    }
}
static int logFile(NSString *path) {
    int fd=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW|O_CLOEXEC,0600);
    struct stat st;
    if(fd<0 || fstat(fd,&st) || !S_ISREG(st.st_mode) || st.st_nlink!=1 || st.st_uid!=geteuid()) {
        if(fd>=0)close(fd);
        fail([NSString stringWithFormat:@"Cannot open private log: %@",path]);
    }
    return fd;
}
static pid_t spawnHost(NSString *binary,NSArray<NSString*> *arguments,NSString *log) {
    validateRegular(binary,NO);
    NSMutableArray<NSString*> *all=[NSMutableArray arrayWithObject:binary];
    [all addObjectsFromArray:arguments];
    char **argv=calloc(all.count+1,sizeof(char*));
    if(!argv)fail(@"Out of memory");
    for(NSUInteger i=0;i<all.count;i++) {
        argv[i]=strdup(all[i].fileSystemRepresentation);
        if(!argv[i]) {for(NSUInteger j=0;j<i;j++)free(argv[j]);free(argv);fail(@"Out of memory");}
    }
    int fd=logFile(log);
    posix_spawn_file_actions_t actions;
    int error=posix_spawn_file_actions_init(&actions);
    BOOL actionsReady=(error==0);
    if(!error)error=posix_spawn_file_actions_adddup2(&actions,fd,STDOUT_FILENO);
    if(!error)error=posix_spawn_file_actions_adddup2(&actions,fd,STDERR_FILENO);
    pid_t pid=-1;
    if(!error)error=posix_spawn(&pid,binary.fileSystemRepresentation,&actions,NULL,argv,environ);
    if(actionsReady)posix_spawn_file_actions_destroy(&actions);close(fd);
    for(NSUInteger i=0;i<all.count;i++)free(argv[i]);
    free(argv);
    if(error){errno=error;systemFail([@"Starting " stringByAppendingString:binary]);}
    return pid;
}
static void stopHost(pid_t *pid) {
    if(*pid<=0)return;
    kill(*pid,SIGTERM);
    int status;
    for(unsigned i=0;i<40;i++) {
        pid_t done=waitpid(*pid,&status,WNOHANG);
        if(done==*pid || (done<0 && errno==ECHILD)){*pid=-1;return;}
        sleepBriefly();
    }
    kill(*pid,SIGKILL);
    while(waitpid(*pid,&status,0)<0 && errno==EINTR){}
    *pid=-1;
}
static void environment(NSString *key,NSString *value) {
    if(setenv(key.UTF8String,value.fileSystemRepresentation,1))systemFail(key);
}
static void cleanEnvironment(void) {
    for(NSString *key in NSProcessInfo.processInfo.environment) {
        if([key hasPrefix:@"CNC_"] || [key hasPrefix:@"DYLD_"] ||
           [key hasPrefix:@"VK_"] || [key hasPrefix:@"DXVK_"] ||
           [key hasPrefix:@"MVK_"] || [key hasPrefix:@"SDL_"] ||
           [key hasPrefix:@"SDL2COMPAT_"] || [key hasPrefix:@"SDL3_"])
            unsetenv(key.UTF8String);
    }
}
static NSString *controlPipe(NSString *argument) {
    char actual[PATH_MAX];
    if(!realpath(argument.fileSystemRepresentation,actual) || strncmp(actual,"/Volumes/Swap/",14))
        fail(@"--control-input requires an owned FIFO below /Volumes/Swap");
    struct stat st;
    if(lstat(argument.fileSystemRepresentation,&st) || !S_ISFIFO(st.st_mode) ||
       st.st_uid!=geteuid() || st.st_nlink!=1)
        fail(@"--control-input must be an owned FIFO, not a symlink");
    return [NSString stringWithUTF8String:actual];
}

/* The GUI frontend transfers one launch to a separate Foundation-only process.
 * The channel is inherited only by Session, never by its game/editor children.
 * READY -> COMMIT -> RUNNING keeps startup failures visible in the frontend. */
static double monotonicNow(void) {
    struct timespec value;
    if(clock_gettime(CLOCK_MONOTONIC,&value))systemFail(@"Reading startup clock");
    return (double)value.tv_sec+(double)value.tv_nsec/1000000000.0;
}
static void installStopSignals(void) {
    struct sigaction action={0};action.sa_handler=signalStop;sigemptyset(&action.sa_mask);
    if(sigaction(SIGINT,&action,NULL) || sigaction(SIGTERM,&action,NULL) || sigaction(SIGHUP,&action,NULL))
        systemFail(@"Installing session signal handlers");
}
static void prepareStartupChannel(int fd) {
    struct stat st;int kind=0;socklen_t length=sizeof kind;uid_t peer;gid_t group;
    if(fd<3 || fstat(fd,&st) || !S_ISSOCK(st.st_mode) ||
       getsockopt(fd,SOL_SOCKET,SO_TYPE,&kind,&length) || kind!=SOCK_STREAM ||
       getpeereid(fd,&peer,&group) || peer!=geteuid())
        fail(@"Ungültiger privater Sitzungs-Startkanal.");
    int flags=fcntl(fd,F_GETFD),status=fcntl(fd,F_GETFL),one=1;
    if(flags<0 || status<0 || fcntl(fd,F_SETFD,flags|FD_CLOEXEC) ||
       fcntl(fd,F_SETFL,status|O_NONBLOCK) || setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof one))
        systemFail(@"Preparing session startup channel");
}
static void waitStartupChannel(int fd,short events,double deadline) {
    for(;;) {
        if(interrupted)fail(@"Der Sitzungsstart wurde unterbrochen.");
        double remaining=deadline-monotonicNow();
        if(remaining<=0)fail(@"Die Sitzungsübergabe hat zu lange gedauert.");
        int milliseconds=(int)(remaining*1000.0);
        if(milliseconds>1000)milliseconds=1000;
        if(milliseconds<1)milliseconds=1;
        struct pollfd item={.fd=fd,.events=events};
        int result=poll(&item,1,milliseconds);
        if(result<0 && errno==EINTR)continue;
        if(result<0)systemFail(@"Waiting for session startup");
        if(!result)continue;
        if(item.revents&POLLNVAL)fail(@"Der Sitzungs-Startkanal ist ungültig.");
        if(item.revents&(events|POLLHUP|POLLERR))return;
    }
}
static void startupBytes(int fd,void *buffer,size_t length,BOOL writing,double deadline) {
    unsigned char *cursor=buffer;
    while(length) {
        waitStartupChannel(fd,writing?POLLOUT:POLLIN,deadline);
        ssize_t count=writing?send(fd,cursor,length,0):recv(fd,cursor,length,0);
        if(count<0 && (errno==EINTR || errno==EAGAIN || errno==EWOULDBLOCK))continue;
        if(count<0)systemFail(@"Transferring session startup");
        if(!count)fail(@"Der Sitzungsprozess hat die Startverbindung vorzeitig geschlossen.");
        cursor+=count;length-=(size_t)count;
    }
}
static void sendStartup(int fd,NSDictionary *message,double deadline) {
    NSError *error=nil;
    NSData *data=[NSJSONSerialization dataWithJSONObject:message options:0 error:&error];
    if(!data || data.length<1 || data.length>16384)fail(@"Ungültige Sitzungs-Startmeldung.");
    uint32_t length=htonl((uint32_t)data.length);
    startupBytes(fd,&length,sizeof length,YES,deadline);
    startupBytes(fd,(void*)data.bytes,data.length,YES,deadline);
}
static NSDictionary *receiveStartup(int fd,double deadline) {
    uint32_t size=0;startupBytes(fd,&size,sizeof size,NO,deadline);size=ntohl(size);
    if(!size || size>16384)fail(@"Ungültige Länge der Sitzungs-Startmeldung.");
    NSMutableData *data=[NSMutableData dataWithLength:size];
    startupBytes(fd,data.mutableBytes,size,NO,deadline);
    id message=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if(![message isKindOfClass:NSDictionary.class] || ![message[@"state"] isKindOfClass:NSString.class])
        fail(@"Ungültige Antwort des Sitzungsprozesses.");
    return message;
}
static void requireStartupState(NSDictionary *message,NSString *state) {
    if([message[@"state"] isEqualToString:@"error"]) {
        NSString *reason=[message[@"message"] isKindOfClass:NSString.class]?message[@"message"]:@"Die Sitzung konnte nicht starten.";
        fail(reason);
    }
    if(![message[@"state"] isEqualToString:state])fail(@"Unerwartete Antwort bei der Sitzungsübergabe.");
}
static void reportStartupError(NSString *reason) {
    if(startupFD<0)return;
    int fd=startupFD;startupFD=-1;
    NSString *message=reason?:@"Die Sitzung konnte nicht starten.";
    if(message.length>2048)message=[message substringToIndex:2048];
    @try {
        sendStartup(fd,@{@"state":@"error",@"message":message},monotonicNow()+1.0);
    } @catch(NSException *unused) {
        (void)unused; /* A closed frontend must not prevent child cleanup. */
    }
    close(fd);
}
static void checkStartingHost(pid_t *pid,NSString *name) {
    if(*pid<=0)return;
    int status=0;pid_t done=waitpid(*pid,&status,WNOHANG);
    if(done<0 && errno==EINTR)return;
    if(done<0)systemFail([@"Checking " stringByAppendingString:name]);
    if(done==*pid) {
        *pid=-1;
        int code=WIFEXITED(status)?WEXITSTATUS(status):128+WTERMSIG(status);
        fail([NSString stringWithFormat:@"%@ wurde bereits beim Start beendet (Status %d). Details stehen im Protokollordner.",name,code]);
    }
}
static void finishStartup(NSString *language,NSString *savedLanguage,NSString *languagePath) {
    if(startupFD>=0) {
        /* Catch immediate exec/dyld/startup exits; game-menu readiness is independent. */
        for(unsigned i=0;i<5;i++) {
            if(interrupted)fail(@"Der Sitzungsstart wurde unterbrochen.");
            checkStartingHost(&clientPID,@"Client/Editor");
            checkStartingHost(&serverPID,@"Spielserver");
            sleepBriefly();
        }
        double deadline=monotonicNow()+PCN_STARTUP_TIMEOUT_SECONDS;
        sendStartup(startupFD,@{@"state":@"ready"},deadline);
        requireStartupState(receiveStartup(startupFD,deadline),@"commit");
        checkStartingHost(&clientPID,@"Client/Editor");
        checkStartingHost(&serverPID,@"Spielserver");
    }
    /* A canceled chooser or rejected handoff never changes the preference. */
    if(![language isEqualToString:savedLanguage])
        atomicData([[language stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding],languagePath);
    if(startupFD>=0) {
        sendStartup(startupFD,@{@"state":@"running"},monotonicNow()+PCN_STARTUP_TIMEOUT_SECONDS);
        close(startupFD);startupFD=-1;
    }
}
#if !PCN_SESSION_HOST
static int duplicatePrivateFD(int fd) {
    int copy=fcntl(fd,F_DUPFD_CLOEXEC,10);
    if(copy<0)systemFail(@"Duplicating startup descriptor");
    return copy;
}
static void stopSessionGroup(pid_t *pid) {
    if(*pid<=0)return;
    pid_t owned=*pid;kill(-owned,SIGTERM);
    /* Keep the group leader unreaped until every possible group signal is sent,
       so its process/group identifier cannot be reused for an unrelated process. */
    for(unsigned i=0;i<40;i++) {
        siginfo_t info={0};
        if(waitid(P_PID,(id_t)owned,&info,WEXITED|WNOHANG|WNOWAIT)) {
            if(errno==EINTR)continue;
            if(errno==ECHILD){*pid=-1;return;}
            break;
        }
        if(info.si_pid==owned)break;
        sleepBriefly();
    }
    kill(-owned,SIGKILL);
    int status;while(waitpid(owned,&status,0)<0 && errno==EINTR){}
    *pid=-1;
}
static NSArray<NSString*> *sessionArguments(NSString *home,NSString *game,NSString *language,BOOL mute,BOOL windowed,
                                            unsigned seconds,NSString *pipe) {
    NSMutableArray<NSString*> *args=[NSMutableArray arrayWithObjects:@"--handoff-fd",@"3",nil];
    [args addObject:[@"--home=" stringByAppendingString:home]];
    if([game isEqualToString:@"map-editor"])[args addObject:@"--editor"];
    else [args addObjectsFromArray:@[@"--game",game]];
    [args addObjectsFromArray:@[@"--language",language]];
    if(mute)[args addObject:@"--mute"];
    if(windowed)[args addObject:@"--windowed"];
    if(seconds)[args addObjectsFromArray:@[@"--seconds",[NSString stringWithFormat:@"%u",seconds]]];
    if(pipe)[args addObjectsFromArray:@[@"--control-input",pipe]];
    return args;
}
static void handoffSession(NSString *binary,NSArray<NSString*> *arguments,NSString *log) {
    validateRegular(binary,NO);
    int raw[2]={-1,-1},channel[2]={-1,-1},output=-1,originalLog=-1;
    posix_spawn_file_actions_t actions;BOOL actionsReady=NO;
    posix_spawnattr_t attributes;BOOL attributesReady=NO;
    char **argv=NULL;NSUInteger argumentCount=0;
    pid_t pid=-1;BOOL transferred=NO;
    @try {
        installStopSignals();
        if(socketpair(AF_UNIX,SOCK_STREAM,0,raw))systemFail(@"Creating session startup channel");
        channel[0]=duplicatePrivateFD(raw[0]);channel[1]=duplicatePrivateFD(raw[1]);
        close(raw[0]);raw[0]=-1;close(raw[1]);raw[1]=-1;
        prepareStartupChannel(channel[0]);prepareStartupChannel(channel[1]);
        originalLog=logFile(log);output=duplicatePrivateFD(originalLog);close(originalLog);originalLog=-1;
        NSMutableArray<NSString*> *all=[NSMutableArray arrayWithObject:binary];[all addObjectsFromArray:arguments];
        argumentCount=all.count;argv=calloc(argumentCount+1,sizeof(char*));
        if(!argv)fail(@"Out of memory");
        for(NSUInteger i=0;i<argumentCount;i++) {
            argv[i]=strdup(all[i].fileSystemRepresentation);if(!argv[i])fail(@"Out of memory");
        }
        int error=posix_spawn_file_actions_init(&actions);actionsReady=(error==0);
        if(!error)error=posix_spawnattr_init(&attributes);attributesReady=(error==0);
        if(!error)error=posix_spawnattr_setpgroup(&attributes,0);
        if(!error)error=posix_spawnattr_setflags(&attributes,POSIX_SPAWN_SETPGROUP|POSIX_SPAWN_CLOEXEC_DEFAULT);
        if(!error)error=posix_spawn_file_actions_addopen(&actions,STDIN_FILENO,"/dev/null",O_RDONLY,0);
        if(!error)error=posix_spawn_file_actions_adddup2(&actions,output,STDOUT_FILENO);
        if(!error)error=posix_spawn_file_actions_adddup2(&actions,output,STDERR_FILENO);
        if(!error)error=posix_spawn_file_actions_adddup2(&actions,channel[1],3);
        if(!error)error=posix_spawn_file_actions_addclose(&actions,channel[0]);
        if(!error)error=posix_spawn_file_actions_addclose(&actions,channel[1]);
        if(!error)error=posix_spawn_file_actions_addclose(&actions,output);
        if(!error)error=posix_spawn(&pid,binary.fileSystemRepresentation,&actions,&attributes,argv,environ);
        if(error){errno=error;systemFail(@"Starting Session");}
        close(channel[1]);channel[1]=-1;
        double deadline=monotonicNow()+PCN_STARTUP_TIMEOUT_SECONDS;
        requireStartupState(receiveStartup(channel[0],deadline),@"ready");
        sendStartup(channel[0],@{@"state":@"commit"},deadline);
        requireStartupState(receiveStartup(channel[0],deadline),@"running");
        transferred=YES;
    } @finally {
        for(unsigned i=0;i<2;i++) {if(raw[i]>=0)close(raw[i]);if(channel[i]>=0)close(channel[i]);}
        if(originalLog>=0)close(originalLog);if(output>=0)close(output);
        if(actionsReady)posix_spawn_file_actions_destroy(&actions);
        if(attributesReady)posix_spawnattr_destroy(&attributes);
        if(argv){for(NSUInteger i=0;i<argumentCount;i++)free(argv[i]);free(argv);}
        if(!transferred)stopSessionGroup(&pid);
    }
}
#endif

#if !PCN_SESSION_HOST
static int runImporter(NSString *binary,NSString *source,NSString *storage,BOOL gui) {
    NSTask *task=[NSTask new];
    task.executableURL=[NSURL fileURLWithPath:binary];
    task.arguments=@[[@"--game=" stringByAppendingString:source], [@"--home=" stringByAppendingString:storage]];
    NSString *log=[storage stringByAppendingPathComponent:@"import.log"];
    int fd=logFile(log);
    ftruncate(fd,0);
    NSFileHandle *handle=[[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    task.standardOutput=handle;task.standardError=handle;
    NSError *error=nil;
    if(![task launchAndReturnError:&error])fail(error.localizedDescription);
    NSWindow *progress=nil;
    if(gui) {
        progress=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,420,112)
            styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        progress.title=@"C&C Remastered Collection";
        NSTextField *label=[NSTextField labelWithString:@"Steam-Spieldateien werden importiert …"];
        label.frame=NSMakeRect(20,66,380,22);[progress.contentView addSubview:label];
        NSProgressIndicator *bar=[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(20,32,380,20)];
        bar.indeterminate=YES;bar.style=NSProgressIndicatorStyleBar;[progress.contentView addSubview:bar];
        [bar startAnimation:nil];[progress center];[progress makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        while(task.running)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
        [progress orderOut:nil];
    } else [task waitUntilExit];
    int status=task.terminationStatus;
    [handle closeFile];
    if(status) {
        NSString *details=[NSString stringWithContentsOfFile:log encoding:NSUTF8StringEncoding error:nil];
        if(gui) {
            NSAlert *alert=[NSAlert new];alert.messageText=@"Import fehlgeschlagen";
            alert.informativeText=details?:@"Bitte überprüfe den Steam-Spielordner.";
            [alert runModal];
        } else fprintf(stderr,"%s",details.UTF8String ?: "Import failed");
    }
    return status;
}
static BOOL chooseImport(NSString *binary,NSString *storage) {
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    panel.title=@"C&C Remastered – Steam-Spielordner auswählen";
    panel.message=@"Wähle den installierten Steam-Ordner CnCRemastered.";
    panel.prompt=@"Importieren";
    panel.canChooseDirectories=YES;panel.canChooseFiles=NO;
    panel.allowsMultipleSelection=NO;
    if([panel runModal]!=NSModalResponseOK)return NO;
    return runImporter(binary,panel.URL.path,storage,YES)==0;
}
#endif
static void usage(void) {
    puts("Launcher [--game tiberian-dawn|red-alert] [--editor] [--language EN-US|DE-DE|FR-FR|ES-ES|PL-PL|RU-RU|ZH-CN|ZH-TW] [--mute] [--windowed] [--seconds 1..86400] [--control-input /Volumes/Swap/owned-fifo]");
}
int main(int argc,char **argv) {
    @autoreleasepool {
        NSString *game=nil,*language=nil,*pipe=nil,*session=nil,*dataHome=nil,*importSource=nil;
        BOOL prepare=NO;
        BOOL mute=NO,windowed=NO,gui=NO;
        unsigned seconds=0;
        int lock=-1,importLock=-1,result=1;
        @try {
            for(int i=1;i<argc;i++) {
#if PCN_SESSION_HOST
                if(!strcmp(argv[i],"--handoff-fd")) {
                    if(startupFD>=0 || i+1>=argc)fail(@"Invalid startup descriptor");
                    char *end=NULL;errno=0;long value=strtol(argv[++i],&end,10);
                    if(errno || !end || *end || value<3 || value>INT_MAX)fail(@"Invalid startup descriptor");
                    startupFD=(int)value;prepareStartupChannel(startupFD);continue;
                }
#endif
                if(!strcmp(argv[i],"--help")){usage();return 0;}
                if(!strcmp(argv[i],"--prepare")){prepare=YES;continue;}
                if(!strcmp(argv[i],"--play"))continue;
                if(!strncmp(argv[i],"--home=",7)){dataHome=[NSString stringWithUTF8String:argv[i]+7];continue;}
                if(!strncmp(argv[i],"--game=",7)){importSource=[NSString stringWithUTF8String:argv[i]+7];continue;}
                if(!strcmp(argv[i],"--game") && i+1<argc)game=[NSString stringWithUTF8String:argv[++i]];
                else if(!strcmp(argv[i],"--editor"))game=@"map-editor";
                else if(!strcmp(argv[i],"--language") && i+1<argc)language=normalizedLanguage([NSString stringWithUTF8String:argv[++i]]);
                else if(!strcmp(argv[i],"--mute"))mute=YES;
                else if(!strcmp(argv[i],"--windowed"))windowed=YES;
                else if(!strcmp(argv[i],"--control-input") && i+1<argc)pipe=controlPipe([NSString stringWithUTF8String:argv[++i]]);
                else if(!strcmp(argv[i],"--seconds") && i+1<argc) {
                    char *end=NULL;errno=0;unsigned long n=strtoul(argv[++i],&end,10);
                    if(errno || !end || *end || n<1 || n>86400)fail(@"Invalid --seconds value");
                    seconds=(unsigned)n;
                } else fail([NSString stringWithFormat:@"Unknown or incomplete option: %s",argv[i]]);
            }
            if(game && ![game isEqualToString:@"tiberian-dawn"] && ![game isEqualToString:@"red-alert"] && ![game isEqualToString:@"map-editor"])
                fail(@"--game must be tiberian-dawn or red-alert");
            struct passwd *account=getpwuid(geteuid());
            if(!account || !account->pw_dir || account->pw_dir[0]!='/')fail(@"Cannot find the current user's home directory");
            NSString *home=[NSString stringWithUTF8String:account->pw_dir];
            NSString *storage=dataHome ?: [home stringByAppendingPathComponent:@"Library/Application Support/Command and Conquer Remastered Collection"];
            storage=storage.stringByStandardizingPath;
            if(!storage.isAbsolutePath)fail(@"The data directory must be absolute.");
            userDirectory(storage);
            NSString *root=[storage stringByAppendingPathComponent:@"State"];
            userDirectory(root);
            userDirectory([root stringByAppendingPathComponent:@"Config"]);
            NSString *languagePath=[root stringByAppendingPathComponent:@"Config/language.txt"];
            NSString *savedLanguage=storedLanguage(languagePath);
            if(!language)language=savedLanguage?:@"EN-US";
            NSString *contents=NSBundle.mainBundle.bundlePath;
            if(![contents.pathExtension isEqualToString:@"app"])fail(@"Run Launcher from its complete .app bundle");
            contents=[contents stringByAppendingPathComponent:@"Contents"];
            NSString *resources=[contents stringByAppendingPathComponent:@"Resources"];
            NSString *data=[storage stringByAppendingPathComponent:@"GameData"];
            NSString *marker=[data stringByAppendingPathComponent:@".pcnative-cnc-stage"];
#if !PCN_SESSION_HOST
            NSString *importer=[contents stringByAppendingPathComponent:@"MacOS/Importer"];
            if(prepare) {
                if(!importSource.length)fail(@"--prepare requires --game=STEAM_FOLDER");
                return runImporter(importer,importSource,storage,NO);
            }
            if(!game) {
                gui=YES;
                [NSApplication sharedApplication];
                [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
                while(![NSFileManager.defaultManager fileExistsAtPath:marker]) {
                    if(!chooseImport(importer,storage))return 0;
                }
            }
#endif
            if(![NSFileManager.defaultManager fileExistsAtPath:marker])fail(@"Import the supported Steam installation first.");
            NSString *frameworks=[contents stringByAppendingPathComponent:@"Frameworks"];
            if(!game) {
#if PCN_SESSION_HOST
                fail(@"Session requires an explicit --game or --editor target.");
#else
                gui=YES;
                do {
                    game=PCNChooseLaunchTarget(data,&language);
                    if(!game)return 0;
                    if([game isEqualToString:@"import"])chooseImport(importer,storage);
                } while([game isEqualToString:@"import"]);
                language=normalizedLanguage(language);
                NSString *logs=[root stringByAppendingPathComponent:@"Logs"];userDirectory(logs);
                NSString *supervisor=[contents stringByAppendingPathComponent:@"MacOS/Session"];
                handoffSession(supervisor,sessionArguments(storage,game,language,mute,windowed,seconds,pipe),
                    [logs stringByAppendingPathComponent:@"session.log"]);
                return 0; /* The GUI frontend itself exits; Session owns the launch. */
#endif
            }
            NSString *importLockPath=[storage stringByAppendingPathComponent:@".import.lock"];
            importLock=open(importLockPath.fileSystemRepresentation,O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0600);
            if(importLock<0 || flock(importLock,LOCK_SH|LOCK_NB))fail(@"Import is currently running.");
            NSString *lockPath=[root stringByAppendingPathComponent:[game isEqualToString:@"map-editor"]?@".pcnative-editor.lock":@".pcnative-run.lock"];
            lock=open(lockPath.fileSystemRepresentation,O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0600);
            if(lock<0)systemFail(lockPath);
            struct stat lockInfo;
            if(fstat(lock,&lockInfo) || !S_ISREG(lockInfo.st_mode) || lockInfo.st_nlink!=1 || lockInfo.st_uid!=geteuid())
                fail(@"Invalid launcher lock");
            if(flock(lock,LOCK_EX|LOCK_NB))fail([game isEqualToString:@"map-editor"]?@"Der Map Editor läuft bereits.":@"C&C Remastered Collection läuft bereits.");
            NSArray<NSString*> *directories=@[@"Mods",@"Replays",@"Saves",@"Config",@"Config/Profile",@"Config/AppData",@"Config/MapEditor",@"Custom_Maps",@"Local_Custom_Maps",@"Local_Custom_Maps/Tiberian_Dawn",@"Local_Custom_Maps/Red_Alert",@"Custom_Map_Previews",@"Logs",@"Logs/Graphics",@"Cache",@"Cache/Temp",@"Cache/MapEditor",@"Cache/MapEditor/Temp",@"Cache/diagnostics",@"Cache/Graphics",@"Cache/Graphics/MoltenVK",@"Cache/Graphics/clang"];
            for(NSString *relative in directories)userDirectory([root stringByAppendingPathComponent:relative]);
            NSString *cache=[root stringByAppendingPathComponent:@"Cache"];
            for(NSString *name in @[@"CONQUER.INI",@"REDALERT.INI"])
                seedDefault([[data stringByAppendingPathComponent:@"Defaults"] stringByAppendingPathComponent:name],
                            [[root stringByAppendingPathComponent:@"Config"] stringByAppendingPathComponent:name]);
            cleanEnvironment();
            installStopSignals();
            if([game isEqualToString:@"map-editor"]) {
                // A self-contained native ARM64 editor; game processes are not needed here.
                for(NSString *key in NSProcessInfo.processInfo.environment)
                    if([key hasPrefix:@"DOTNET_"] || [key hasPrefix:@"CORECLR_"] || [key hasPrefix:@"COMPlus_"])
                        unsetenv(key.UTF8String);
                NSString *editor=[resources stringByAppendingPathComponent:@"MapEditor/cncmap-editor"];
                NSString *editorCache=[cache stringByAppendingPathComponent:@"MapEditor"];
                environment(@"TMPDIR",[editorCache stringByAppendingPathComponent:@"Temp"]);
                environment(@"XDG_CONFIG_HOME",[root stringByAppendingPathComponent:@"Config/MapEditor"]);
                environment(@"XDG_CACHE_HOME",editorCache);
                environment(@"DOTNET_CLI_TELEMETRY_OPTOUT",@"1");
                clientPID=spawnHost(editor,@[@"--game",data,@"--user-data",root],
                    [root stringByAppendingPathComponent:@"Logs/map-editor.log"]);
                finishStartup(language,savedLanguage,languagePath);
                for(;;) {
                    int status=0;pid_t done=waitpid(clientPID,&status,WNOHANG);
                    if(done==clientPID){clientPID=-1;result=WIFEXITED(status)?WEXITSTATUS(status):128+WTERMSIG(status);break;}
                    if(done<0 && errno!=EINTR)systemFail(@"Waiting for Map Editor");
                    if(interrupted){result=128+interrupted;break;}
                    sleepBriefly();
                }
                if(result && !interrupted)fail([@"Der Map Editor wurde mit einem Fehler beendet. Details: "
                    stringByAppendingString:[root stringByAppendingPathComponent:@"Logs/map-editor.log"]]);
                return result;
            }
            environment(@"CNC_USER_DATA_ROOT",root);
            environment(@"CNC_USER_METAL_HUD_PREFERENCE",@"1");
            environment(@"CNC_FORCE_WINDOWED",windowed?@"1":@"0");
            environment(@"MTL_HUD_ENABLED",@"1");
            environment(@"SDL_RENDER_DRIVER",@"metal");
            environment(@"DYLD_LIBRARY_PATH",frameworks);
            // SDL and DXVK must share the loader, not mix its VkInstance with the direct ICD.
            environment(@"SDL_VULKAN_LIBRARY",[frameworks stringByAppendingPathComponent:@"libvulkan.1.dylib"]);
            environment(@"DXVK_WSI_DRIVER",@"SDL2");
            environment(@"DXVK_LOG_PATH",[root stringByAppendingPathComponent:@"Logs/Graphics"]);
            for(NSString *key in @[@"DXVK_STATE_CACHE_PATH",@"DXVK_SHADER_CACHE_PATH",@"XDG_CACHE_HOME"])
                environment(key,[cache stringByAppendingPathComponent:@"Graphics"]);
            environment(@"MVK_CONFIG_PIPELINE_CACHE_PATH",[cache stringByAppendingPathComponent:@"Graphics/MoltenVK"]);
            // Avoid the observed Metal cold-start crash in optional binary-archive recompilation.
            environment(@"MVK_CONFIG_BINARY_ARCHIVE",@"0");
            environment(@"CLANG_MODULE_CACHE_PATH",[cache stringByAppendingPathComponent:@"Graphics/clang"]);
            environment(@"TMPDIR",[cache stringByAppendingPathComponent:@"Temp"]);
            NSString *icd=[cache stringByAppendingPathComponent:@"MoltenVK_icd.json"];
            NSDictionary *descriptor=@{@"file_format_version":@"1.0.0",@"ICD":@{@"library_path":[frameworks stringByAppendingPathComponent:@"libMoltenVK.dylib"],@"api_version":@"1.3.0",@"is_portability_driver":@YES}};
            NSError *jsonError=nil;NSData *icdData=[NSJSONSerialization dataWithJSONObject:descriptor options:NSJSONWritingPrettyPrinted error:&jsonError];
            if(!icdData)fail(jsonError.localizedDescription);
            atomicData(icdData,icd);
            environment(@"VK_ICD_FILENAMES",icd);
            uint64_t token=0;
            for(unsigned tries=0;tries<8;tries++) {
                arc4random_buf(&token,sizeof token);
                NSString *name=[NSString stringWithFormat:@".pcnative-ipc-%016llx",(unsigned long long)token];
                NSString *candidate=[cache stringByAppendingPathComponent:name];
                if(!mkdir(candidate.fileSystemRepresentation,0700)){session=candidate;environment(@"CNC_LOCAL_IPC",name);break;}
                if(errno!=EEXIST)systemFail(candidate);
            }
            if(!session)fail(@"Cannot allocate a private IPC session");
            initializeSessionLock(session);
            NSString *macos=[contents stringByAppendingPathComponent:@"MacOS"];
            environment(@"SDL_AUDIODRIVER",@"dummy");environment(@"SDL_AUDIO_DRIVER",@"dummy");
            serverPID=spawnHost([macos stringByAppendingPathComponent:@"InstanceServer"],
                @[[data stringByAppendingPathComponent:@"InstanceServerG.exe"],@"--headless",@"--permissive",@"--game-args",
                  @"GAME_INDEX=0 CLIENT_PORT=16000 RUN_AS_APP NO_AUTO_EXIT LAUNCH_FROM_CLIENT= NOSTEAM"],
                [root stringByAppendingPathComponent:@"Logs/instance-server.log"]);
            environment(@"SDL_AUDIODRIVER",mute?@"dummy":@"coreaudio");
            environment(@"SDL_AUDIO_DRIVER",mute?@"dummy":@"coreaudio");
            if(pipe)environment(@"CNC_INPUT_PIPE",pipe);
            NSString *tail=[NSString stringWithFormat:@"GAME_INDEX=0 %@ LANGUAGE=%@ SCREENWIDTH=1280 SCREENHEIGHT=720",
                [game isEqualToString:@"red-alert"]?@"REDALERT":@"TIBERIANDAWN",language];
            NSMutableArray<NSString*> *args=[@[[data stringByAppendingPathComponent:@"ClientG.exe"],@"--permissive",@"--game-args",tail] mutableCopy];
            if(seconds)[args addObjectsFromArray:@[@"--seconds",[NSString stringWithFormat:@"%u",seconds]]];
            clientPID=spawnHost([macos stringByAppendingPathComponent:@"Client"],args,[root stringByAppendingPathComponent:@"Logs/client.log"]);
            finishStartup(language,savedLanguage,languagePath);
            for(;;) {
                int status=0;pid_t done=waitpid(clientPID,&status,WNOHANG);
                if(done==clientPID){clientPID=-1;result=WIFEXITED(status)?WEXITSTATUS(status):128+WTERMSIG(status);break;}
                if(done<0 && errno!=EINTR)systemFail(@"Waiting for client");
                done=waitpid(serverPID,&status,WNOHANG);
                if(done==serverPID){serverPID=-1;fail([@"Der Spielserver wurde beendet. Details: " stringByAppendingString:[root stringByAppendingPathComponent:@"Logs/instance-server.log"]]);}
                if(done<0 && errno!=EINTR)systemFail(@"Waiting for server");
                if(interrupted){result=128+interrupted;break;}
                sleepBriefly();
            }
        } @catch(NSException *error) {
            stopHost(&clientPID);stopHost(&serverPID);
            reportStartupError(error.reason);
            fprintf(stderr,"[cnc-launcher] %s\n",error.reason.UTF8String);
#if !PCN_SESSION_HOST
            if(gui && !interrupted) {
                [NSApplication sharedApplication];
                NSAlert *alert=[NSAlert new];alert.messageText=@"C&C Remastered Collection konnte nicht starten";
                alert.informativeText=error.reason?:@"Unbekannter Fehler";[alert runModal];
            }
#endif
            result=interrupted?128+interrupted:1;
        } @finally {
            stopHost(&clientPID);stopHost(&serverPID);
            if(session)[NSFileManager.defaultManager removeItemAtPath:session error:NULL];
            if(lock>=0)close(lock);
            if(importLock>=0)close(importLock);
            if(startupFD>=0){close(startupFD);startupFD=-1;}
        }
        return result;
    }
}
