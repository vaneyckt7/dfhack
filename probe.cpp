// Which ways of clearing a console work? Sets the console up the way Console-windows.cpp does.
// probe.exe <method> [log]      own console (AllocConsole), checks the buffer afterwards
// probe.exe pty <method>        runs "child <method>" in a pseudo console (what Windows Terminal uses)
#define _WIN32_WINNT 0x0A00
#define NOMINMAX
#include <windows.h>
#include <io.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>
#include <vector>
#ifndef ENABLE_VIRTUAL_TERMINAL_PROCESSING
#define ENABLE_VIRTUAL_TERMINAL_PROCESSING 4
#endif
static HANDLE out; static FILE *con; static FILE *logf_;
static void fill_clear() {
    CONSOLE_SCREEN_BUFFER_INFO i; GetConsoleScreenBufferInfo(out,&i);
    DWORD n, cells = i.dwSize.X*i.dwSize.Y; COORD o={0,0};
    FillConsoleOutputCharacterA(out,' ',cells,o,&n); FillConsoleOutputAttribute(out,i.wAttributes,cells,o,&n);
    SetConsoleCursorPosition(out,o);
}
static void setup(bool inherit) {
    SECURITY_ATTRIBUTES sa={sizeof sa,NULL,TRUE};
    out=CreateFileA("CONOUT$",GENERIC_READ|GENERIC_WRITE,3,inherit?&sa:NULL,OPEN_EXISTING,0,NULL);
    HANDLE in=CreateFileA("CONIN$",GENERIC_READ|GENERIC_WRITE,3,inherit?&sa:NULL,OPEN_EXISTING,0,NULL);
    SetStdHandle(STD_OUTPUT_HANDLE,out); SetStdHandle(STD_ERROR_HANDLE,out); SetStdHandle(STD_INPUT_HANDLE,in);
    con=_fdopen(_open_osfhandle((intptr_t)out,_O_TEXT),"w"); setvbuf(con,NULL,_IONBF,0);
}
static bool gui_cls(const std::string&m){return m=="gui-old"||m=="gui-new"||m=="gui-inherit";}
static std::string clear(const std::string &m) {
    char b[100]="";
    if (m=="none") ;
    else if (m=="cls"||gui_cls(m)||m=="cls-inherit") sprintf(b,"system=%d",system("cls"));
    else if (m=="ansi") fputs("\x1b[2J\x1b[3J\x1b[H",con);
    else if (m=="ansi-vt") {
        DWORD mode=0; GetConsoleMode(out,&mode); BOOL ok=SetConsoleMode(out,mode|ENABLE_VIRTUAL_TERMINAL_PROCESSING);
        fputs("\x1b[2J\x1b[3J\x1b[H",con); SetConsoleMode(out,mode); sprintf(b,"mode was %lu, vt ok=%d",mode,ok);
    }
    else if (m=="fill") fill_clear();
    else if (m=="both"||m=="gui-both") { DWORD mode=0; GetConsoleMode(out,&mode); SetConsoleMode(out,mode|ENABLE_VIRTUAL_TERMINAL_PROCESSING); fputs("\x1b[2J\x1b[3J",con); SetConsoleMode(out,mode); fill_clear(); }
    return b;
}
static void text() { for (int i=0;i<300;i++) fprintf(con,"line %d\n",i); }
static int nonblank(SHORT &top) {
    CONSOLE_SCREEN_BUFFER_INFO i; GetConsoleScreenBufferInfo(out,&i); int c=0; std::vector<char> b(i.dwSize.X); DWORD n; top=-1;
    for (SHORT y=0;y<i.dwSize.Y;y++){ COORD p={0,y}; ReadConsoleOutputCharacterA(out,b.data(),i.dwSize.X,p,&n);
        for(DWORD k=0;k<n;k++) if(b[k]!=' '&&b[k]){c++; if(top<0)top=y;} }
    return c;
}
static int pty(const char *exe,const std::string &m) {
    typedef HRESULT (WINAPI *C)(COORD,HANDLE,HANDLE,DWORD,void**); typedef void (WINAPI *X)(void*);
    HMODULE k=GetModuleHandleA("kernel32"); C create=(C)(void*)GetProcAddress(k,"CreatePseudoConsole"); X close=(X)(void*)GetProcAddress(k,"ClosePseudoConsole");
    if(!create){printf("no conpty\n");return 0;}
    HANDLE ir,iw,or_,ow; CreatePipe(&ir,&iw,0,0); CreatePipe(&or_,&ow,0,0); COORD s={80,25}; void *h; create(s,ir,ow,0,&h); CloseHandle(ir); CloseHandle(ow);
    SIZE_T z=0; InitializeProcThreadAttributeList(0,1,0,&z); STARTUPINFOEXA si={}; si.StartupInfo.cb=sizeof si; si.StartupInfo.dwFlags=STARTF_USESTDHANDLES;
    si.lpAttributeList=(LPPROC_THREAD_ATTRIBUTE_LIST)malloc(z); InitializeProcThreadAttributeList(si.lpAttributeList,1,0,&z);
    UpdateProcThreadAttribute(si.lpAttributeList,0,0x00020016,h,sizeof h,0,0);
    std::string cmd=std::string("\"")+exe+"\" child "+m; PROCESS_INFORMATION pi;
    if(!CreateProcessA(0,&cmd[0],0,0,FALSE,EXTENDED_STARTUPINFO_PRESENT,0,0,&si.StartupInfo,&pi)){printf("spawn %lu\n",GetLastError());return 1;}
    struct R{HANDLE h;std::string s;} r{or_,""};
    HANDLE t=CreateThread(0,0,[](void*p)->DWORD{R*r=(R*)p;char b[4096];DWORD n;while(ReadFile(r->h,b,sizeof b,&n,0)&&n)r->s.append(b,n);return 0;},&r,0,0);
    WaitForSingleObject(pi.hProcess,20000); Sleep(500); close(h); WaitForSingleObject(t,5000);
    size_t p=r.s.find("line 299"); std::string tail=p==std::string::npos?r.s:r.s.substr(p+8), e; for(char c:tail){ if(c==27)e+="\\e"; else if(c<32){char q[8];sprintf(q,"\\x%02x",c);e+=q;} else e+=c; if(e.size()>300)break;}
    printf("pty %-11s scrollback cleared (ESC[3J sent to terminal): %s | after last line: %s\n",m.c_str(),tail.find("\x1b[3J")!=std::string::npos?"YES":"no",e.c_str()); return 0;
}
static int run(int c,char**v) {
    std::string m=v[1];
    if(m=="pty") return pty(v[0],v[2]);
    if(m=="child"){ setup(false); text(); clear(v[2]); fputs("AFTER\n",con); return 0; }
    logf_=fopen(v[2],"a"); bool gui=m.rfind("gui-",0)==0; if(gui){ freopen("stdout.log","w",stdout); freopen("stderr.log","w",stderr);} else FreeConsole(); if(!AllocConsole()){fprintf(logf_,"AllocConsole %lu\n",GetLastError());return 1;}
    if(m=="gui-old"){ out=GetStdHandle(STD_OUTPUT_HANDLE); con=_fdopen(_open_osfhandle((intptr_t)out,_O_TEXT),"w"); setvbuf(con,NULL,_IONBF,0);} else setup(m=="cls-inherit"||m=="gui-inherit"); // gui-old: before #6060
    CONSOLE_SCREEN_BUFFER_INFO i; GetConsoleScreenBufferInfo(out,&i); i.dwSize.Y=999; SetConsoleScreenBufferSize(out,i.dwSize);
    text(); SHORT t; int before=nonblank(t); std::string info=clear(m); int after=nonblank(t); GetConsoleScreenBufferInfo(out,&i);
    fprintf(logf_,"%-11s nonblank %d -> %d (first row %d) cursor %d,%d window top %d %s\n",m.c_str(),before,after,t,i.dwCursorPosition.X,i.dwCursorPosition.Y,i.srWindow.Top,info.c_str()); if(gui){fflush(stdout); FILE*f=fopen("stdout.log","rb"); int ch,ff=0; while(f&&(ch=fgetc(f))!=EOF) if(ch==12) ff++; fprintf(logf_,"            fd(stdout)=%d fd(con)=%d form feeds in stdout.log: %d\n",_fileno(stdout),_fileno(con),ff);} fclose(logf_); return 0;
}
#ifdef GUI
int WINAPI WinMain(HINSTANCE,HINSTANCE,LPSTR,int){return run(__argc,__argv);}
#else
int main(int c,char**v){return run(c,v);}
#endif
