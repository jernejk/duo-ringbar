// Blood 0.0.26 emits MSVC-targeted LLVM objects. Compile and link against
// the portable LLVM-MinGW UCRT instead, following Portable/cross-win/clang.
#include <process.h>
#include <string>
#include <vector>
#include <cstdlib>
#include <cstdio>

int wmain(int argc, wchar_t **argv) {
    if (argc < 2) return 2;
    std::wstring first = argv[1];
    std::vector<std::wstring> args{_wgetenv(L"RB_CLANG")};
    if (first.starts_with(L"@") && argc >= 5 && std::wstring(argv[2]) == L"-o") {
        args.insert(args.end(), {L"-shared", L"-static", L"-s", argv[1], L"-o", argv[3],
            L"-Wl,--out-implib," + std::wstring(argv[3]) + L".a",
            L"-lsynchronization", L"-lbcrypt", L"-lntdll", L"-lws2_32"});
    } else if (first==L"-c" || first==L"--version" || first==L"-v") {
        for (int i=1;i<argc;i++) {
            std::wstring a=argv[i];
            if (a==L"--target=x86_64-pc-windows-msvc" || a==L"-fms-runtime-lib=dll" ||
                a==L"-mno-incremental-linker-compatible") continue;
            args.push_back(a);
        }
    } else {
        fwprintf(stderr,L"Unexpected argument %ls\n",argv[1]);
        return 2;
    }
    auto clang=args.front();
    std::vector<const wchar_t*> command;
    for (auto &a:args) {
        a=L"\""+a+L"\"";
        command.push_back(a.c_str());
    }
    command.push_back(nullptr);
    return (int)_wspawnv(_P_WAIT,clang.c_str(),command.data());
}
