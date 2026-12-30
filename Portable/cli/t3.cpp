#include "aggregate.hpp"
#include "local.hpp"
#include <chrono>
#include <cstdlib>
#include <stdexcept>
#ifdef _WIN32
#include <windows.h>
#else
#include <cerrno>
#include <fcntl.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

// Only the installed local launcher, with fixed subcommands and validated
// numeric days. No PATH search, user-provided command, stderr capture or files.
namespace {
namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;
constexpr auto unavailable = "Cannot read local T3 usage. Check the installed CLI and running desktop.";
void check(bool ok) { local::require(ok,unavailable); }

#ifdef _WIN32
struct Handle {
    HANDLE value = nullptr;
    ~Handle() { close(); }
    void close() {
        if (value && value!=INVALID_HANDLE_VALUE) CloseHandle(value);
        value=nullptr;
    }
};
fs::path launcherPath() {
    auto home=_wgetenv(L"USERPROFILE");
    check(home && fs::path(home).is_absolute());
    auto launcher=fs::path(home)/L".t3/bin/t3.cmd";
    launcher.make_preferred();
    check(launcher.root_name().wstring().size()==2 &&
          GetDriveTypeW(launcher.root_path().c_str())==DRIVE_FIXED &&
          launcher.native().find_first_of(L"\"%!\r\n")==std::wstring::npos &&
          fs::is_regular_file(fs::symlink_status(launcher)));
    return launcher;
}
std::string capture(const std::vector<std::string>& args) {
    auto launcher=launcherPath();
    wchar_t sys[MAX_PATH]{};
    auto length=GetSystemDirectoryW(sys,MAX_PATH);
    check(length>0 && length<MAX_PATH);
    auto cmd=fs::path(sys)/L"cmd.exe";
    std::wstring line=L"cmd.exe /d /v:off /s /c \"\""+launcher.native()+L"\"";
    for (const auto& arg : args) line+=L" "+std::wstring(arg.begin(),arg.end());
    line+=L"\"";
    SECURITY_ATTRIBUTES sa{sizeof(sa),nullptr,TRUE};
    Handle read,write,sink,job;
    check(CreatePipe(&read.value,&write.value,&sa,0) &&
          SetHandleInformation(read.value,HANDLE_FLAG_INHERIT,0));
    sink.value=CreateFileW(L"NUL",GENERIC_READ|GENERIC_WRITE,FILE_SHARE_READ|FILE_SHARE_WRITE,
                           &sa,OPEN_EXISTING,0,nullptr);
    job.value=CreateJobObjectW(nullptr,nullptr);
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    limits.BasicLimitInformation.LimitFlags=JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    check(sink.value!=INVALID_HANDLE_VALUE && job.value &&
          SetInformationJobObject(job.value,JobObjectExtendedLimitInformation,&limits,sizeof(limits)));
    STARTUPINFOEXW si{};
    si.StartupInfo.cb=sizeof(si);
    si.StartupInfo.dwFlags=STARTF_USESTDHANDLES;
    si.StartupInfo.hStdInput=si.StartupInfo.hStdError=sink.value;
    si.StartupInfo.hStdOutput=write.value;
    SIZE_T size=0;
    InitializeProcThreadAttributeList(nullptr,1,0,&size);
    std::vector<unsigned char> storage(size);
    si.lpAttributeList=reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
    check(InitializeProcThreadAttributeList(si.lpAttributeList,1,0,&size));
    HANDLE handles[]{sink.value,write.value};
    PROCESS_INFORMATION pi{};
    bool started=UpdateProcThreadAttribute(si.lpAttributeList,0,PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                            handles,sizeof(handles),nullptr,nullptr) &&
          CreateProcessW(cmd.c_str(),line.data(),nullptr,nullptr,TRUE,
                         CREATE_NO_WINDOW|CREATE_SUSPENDED|EXTENDED_STARTUPINFO_PRESENT,
                         nullptr,sys,&si.StartupInfo,&pi);
    DeleteProcThreadAttributeList(si.lpAttributeList);
    check(started);
    Handle process{pi.hProcess}, thread{pi.hThread};
    write.close();
    if (!AssignProcessToJobObject(job.value,process.value) || ResumeThread(thread.value)==DWORD(-1)) {
        TerminateProcess(process.value,1);
        check(false);
    }
    std::string result;
    auto end=Clock::now()+std::chrono::seconds(40);
    for (;;) {
        check(Clock::now()<end);
        DWORD ready=0;
        if (!PeekNamedPipe(read.value,nullptr,0,nullptr,&ready,nullptr)) {
            check(GetLastError()==ERROR_BROKEN_PIPE);
            break;
        }
        if (!ready) { Sleep(10); continue; }
        char data[16384];
        DWORD n=0;
        check(ReadFile(read.value,data,sizeof(data),&n,nullptr) && n);
        result.append(data,n);
        check(result.size()<=8*1024*1024);
    }
    DWORD status=1;
    auto left=std::chrono::duration_cast<std::chrono::milliseconds>(end-Clock::now()).count();
    check(left>0 && WaitForSingleObject(process.value,DWORD(left))==WAIT_OBJECT_0 &&
          GetExitCodeProcess(process.value,&status) && status==0);
    return result;
}
#else
fs::path launcherPath() {
    auto user=getpwuid(getuid());
    check(user && user->pw_dir && user->pw_dir[0]=='/');
    auto launcher=fs::path(user->pw_dir)/".t3/bin/t3";
    check(access(launcher.c_str(),X_OK)==0 && fs::is_regular_file(launcher));
    return launcher;
}
std::string capture(const std::vector<std::string>& args) {
    auto launcher=launcherPath();
    std::vector<char*> argv{const_cast<char*>(launcher.c_str())};
    for (const auto& arg : args) argv.push_back(const_cast<char*>(arg.c_str()));
    argv.push_back(nullptr);
    int fd[2];
    check(pipe(fd)==0);
    auto pid=fork();
    if (pid==0) {
        if (setpgid(0,0)) _exit(1);
        int sink=open("/dev/null",O_RDWR);
        if (sink<0 || dup2(fd[1],1)<0 || dup2(sink,2)<0 || dup2(sink,0)<0) _exit(1);
        close(sink); close(fd[0]); close(fd[1]);
        execv(launcher.c_str(),argv.data());
        _exit(1);
    }
    close(fd[1]);
    if (pid<0) { close(fd[0]); check(false); }
    struct Child {
        pid_t pid;
        int pipe;
        ~Child() {
            close(pipe);
            if (pid>0) {
                kill(-pid,SIGKILL);
                kill(pid,SIGKILL);
                while (waitpid(pid,nullptr,0)<0 && errno==EINTR) {}
            }
        }
    } child{pid,fd[0]};
    auto end=Clock::now()+std::chrono::seconds(40);
    std::string result;
    pollfd p{fd[0],POLLIN,0};
    while (true) {
        check(Clock::now()<end);
        int rc=poll(&p,1,200);
        if (!rc || (rc<0 && errno==EINTR)) continue;
        check(rc>0);
        char data[16384];
        auto n=read(fd[0],data,sizeof(data));
        if (n<0 && errno==EINTR) continue;
        check(n>=0);
        if (!n) break;
        result.append(data,n);
        check(result.size()<=8*1024*1024);
    }
    int status=0;
    while (true) {
        check(Clock::now()<end);
        auto rc=waitpid(pid,&status,WNOHANG);
        if (rc==pid) break;
        check(rc==0 || errno==EINTR);
        usleep(10000);
    }
    child.pid=0;
    check(WIFEXITED(status) && WEXITSTATUS(status)==0);
    return result;
}
#endif
} // namespace

bool t3Installed() {
    try { launcherPath(); return true; }
    catch (const std::exception&) { return false; }
}

std::string runT3(const Options& o) {
    if (!o.path.empty()) return local::document(o.path);
    local::require(t3Installed(),"T3 launcher unavailable. Check the personal T3 installation or select an offline aggregate.");
    std::vector<std::string> args{"usage",o.history() ? o.command : "limits"};
    if (o.history()) args.insert(args.end(),{"--since",o.since,"--until",o.until});
    return capture(args);
}
