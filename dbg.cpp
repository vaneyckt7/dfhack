// Runs the REAL Console-windows.cpp in a child started the way a debugger may start DF.
// dbg.exe            : launcher, tries every case
// dbg.exe child NAME : stands in for DF
#define NOMINMAX
#include <windows.h>
#include <stdio.h>
#include <string>
#include <string.h>
#include <thread>
#include <vector>
#include "Console.h"
using namespace DFHack;

static std::string screen(HANDLE o){ // the text really visible in the console window
  CONSOLE_SCREEN_BUFFER_INFO i={}; if(!GetConsoleScreenBufferInfo(o,&i)) return "<no console>";
  std::string all; for(SHORT y=0;y<30&&y<i.dwSize.Y;y++){ std::vector<char> b(i.dwSize.X); DWORD n=0; ReadConsoleOutputCharacterA(o,b.data(),i.dwSize.X,{0,y},&n);
    std::string s(b.data(),n); while(!s.empty()&&(s.back()==' '||!s.back())) s.pop_back(); if(!s.empty()) all+="["+s+"]"; } return all; }
static void key(HANDLE in, WORD vk, char ch){ INPUT_RECORD r={}; r.EventType=KEY_EVENT; r.Event.KeyEvent.bKeyDown=TRUE; r.Event.KeyEvent.wRepeatCount=1; r.Event.KeyEvent.wVirtualKeyCode=vk; r.Event.KeyEvent.uChar.AsciiChar=ch; DWORD n; WriteConsoleInputA(in,&r,1,&n); }

static void hs(FILE*lg,const char*w){ fprintf(lg,"\n    %-14s",w); for(DWORD k:{STD_INPUT_HANDLE,STD_OUTPUT_HANDLE,STD_ERROR_HANDLE}){ HANDLE h=GetStdHandle(k); SetLastError(0); DWORD t=GetFileType(h),e=GetLastError(),m; const char*n=t==FILE_TYPE_PIPE?"pipe":t==FILE_TYPE_DISK?"file":t==FILE_TYPE_CHAR?(GetConsoleMode(h,&m)?"console":"nul/char"):e==ERROR_INVALID_HANDLE?"CLOSED":"none"; fprintf(lg," %p=%s",h,n);} fflush(lg);}
static int child(const char *name){
  std::string f=std::string("r_")+name+".log"; FILE *lg=fopen(f.c_str(),"w");
  fprintf(lg,"%-22s debugger=%d ",name,IsDebuggerPresent()); fflush(lg);
  hs(lg,"at start"); if(!strstr(name,"nofreopen"))
  { freopen("c_stdout.log","w",stdout); freopen("c_stderr.log","w",stderr); } // as Core does
  hs(lg,"after freopen");
  Console con; bool ok=con.init(false);
  HANDLE o=CreateFileA("CONOUT$",GENERIC_READ|GENERIC_WRITE,3,NULL,OPEN_EXISTING,0,NULL), in=CreateFileA("CONIN$",GENERIC_READ|GENERIC_WRITE,3,NULL,OPEN_EXISTING,0,NULL);
  hs(lg,"after init"); fprintf(lg,"\n    ");
  con.print("startup message\n");
  CommandHistory h; std::string out; int rc=-9; bool done=false;
  std::thread([&]{ rc=con.lineedit("[DFHack]# ",out,h); done=true; }).detach();
  Sleep(500); key(in,'L','l'); key(in,'S','s'); key(in,VK_RETURN,13); Sleep(700);
  fprintf(lg,"init=%d screen=%s typed 'ls': returned=%d rc=%d got=[%s]\n",ok,screen(o).c_str(),done,rc,done?out.c_str():""); fclose(lg);
  TerminateProcess(GetCurrentProcess(),0); return 0; }

static void run(FILE *lg,const char *name,int handles,bool debug){
  SECURITY_ATTRIBUTES sa={sizeof sa,NULL,TRUE}; HANDLE ir=0,iw=0,ow=0,orr=0; STARTUPINFOA si={sizeof si};
  if(handles==1){ CreatePipe(&ir,&iw,&sa,0); CreatePipe(&orr,&ow,&sa,1<<20); }
  if(handles==2){ ir=CreateFileA("NUL",GENERIC_READ,3,&sa,OPEN_EXISTING,0,NULL); ow=CreateFileA("NUL",GENERIC_WRITE,3,&sa,OPEN_EXISTING,0,NULL); }
  if(handles==3){ CreatePipe(&orr,&ow,&sa,1<<20); }
  if(handles){ si.dwFlags=STARTF_USESTDHANDLES; si.hStdInput=ir; si.hStdOutput=ow; si.hStdError=ow; }
  char exe[MAX_PATH]; GetModuleFileNameA(NULL,exe,MAX_PATH); std::string cmd=std::string("\"")+exe+"\" child "+name; PROCESS_INFORMATION p={};
  if(!CreateProcessA(NULL,cmd.data(),NULL,NULL,TRUE,debug?DEBUG_ONLY_THIS_PROCESS:0,NULL,NULL,&si,&p)){ fprintf(lg,"%s: CreateProcess %lu\n",name,GetLastError()); return; }
  DWORD end=GetTickCount()+15000; bool ended=false;
  if(debug){ DEBUG_EVENT e; bool first=true; while(GetTickCount()<end&&!ended){ if(!WaitForDebugEvent(&e,500)) continue; DWORD c=DBG_CONTINUE;
      if(e.dwDebugEventCode==EXCEPTION_DEBUG_EVENT){ if(first) first=false; else { c=DBG_EXCEPTION_NOT_HANDLED; fprintf(lg,"  exception %lx\n",e.u.Exception.ExceptionRecord.ExceptionCode);} }
      if(e.dwDebugEventCode==CREATE_PROCESS_DEBUG_EVENT) CloseHandle(e.u.CreateProcessInfo.hFile);
      ended=e.dwDebugEventCode==EXIT_PROCESS_DEBUG_EVENT; ContinueDebugEvent(e.dwProcessId,e.dwThreadId,c);} }
  else ended=WaitForSingleObject(p.hProcess,15000)==WAIT_OBJECT_0;
  if(!ended){ TerminateProcess(p.hProcess,1); }
  char b[4096]; FILE *r=fopen((std::string("r_")+name+".log").c_str(),"r"); if(r){ while(fgets(b,sizeof b,r)) fputs(b,lg); fclose(r);} if(!ended) fprintf(lg,"  HUNG, killed\n");
  if(orr){ DWORD n=0,av=0; PeekNamedPipe(orr,NULL,0,NULL,&av,NULL); if(av){ if(av>300)av=300; ReadFile(orr,b,av,&n,NULL);} b[n]=0; for(char*q=b;*q;q++) if((unsigned char)*q<32) *q='|'; fprintf(lg,"  sent to the parent's pipe instead: [%s]\n",b); }
  fflush(lg); }

int WINAPI WinMain(HINSTANCE,HINSTANCE,LPSTR,int){
  if(__argc>2) return child(__argv[2]);
  FILE *lg=fopen("dbg.log","w");
  const char *n[]={"nohandles","pipes","nul","outpipe"};
  for(int d=0;d<2;d++) for(int k=0;k<4;k++) run(lg,(std::string(d?"debug-":"plain-")+n[k]).c_str(),k,d);
  run(lg,"plain-outpipe-nofreopen",3,false); run(lg,"plain-pipes-nofreopen",1,false);
  fclose(lg); return 0; }
