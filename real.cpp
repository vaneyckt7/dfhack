// drives the REAL Console-windows.cpp + ColorText.cpp
#define NOMINMAX
#include <windows.h>
#include <stdio.h>
#include <thread>
#include <vector>
#include "Console.h"
using namespace DFHack;
static FILE *lg;
static std::string row(HANDLE o, SHORT y){ CONSOLE_SCREEN_BUFFER_INFO i; GetConsoleScreenBufferInfo(o,&i); std::vector<char> b(i.dwSize.X); DWORD n=0; COORD p={0,y}; ReadConsoleOutputCharacterA(o,b.data(),i.dwSize.X,p,&n); std::string s(b.data(),n); while(!s.empty()&&(s.back()==' '||!s.back()))s.pop_back(); return s; }
static void dump(const char*w, HANDLE o){ CONSOLE_SCREEN_BUFFER_INFO i={}; GetConsoleScreenBufferInfo(o,&i); int c=0; for(SHORT y=0;y<i.dwSize.Y;y++) if(!row(o,y).empty()) c++; DWORD m=0; GetConsoleMode(o,&m); WORD a=0; DWORD n; COORD z={5,(SHORT)(i.dwSize.Y-1)}; ReadConsoleOutputAttribute(o,&a,1,z,&n);
 fprintf(lg,"%-34s size %dx%d rows used %d cursor %d,%d top %d mode %lu attr(last row) %x | row0 [%s] row1 [%s]\n",w,i.dwSize.X,i.dwSize.Y,c,i.dwCursorPosition.X,i.dwCursorPosition.Y,i.srWindow.Top,m,a,row(o,0).c_str(),row(o,1).c_str()); fflush(lg);}
static void key(HANDLE in, WORD vk, char ch){ INPUT_RECORD r={}; r.EventType=KEY_EVENT; r.Event.KeyEvent.bKeyDown=TRUE; r.Event.KeyEvent.wRepeatCount=1; r.Event.KeyEvent.wVirtualKeyCode=vk; r.Event.KeyEvent.uChar.AsciiChar=ch; DWORD n; WriteConsoleInputA(in,&r,1,&n); }
struct C : Console { using Console::begin_batch; using Console::end_batch; using Console::add_text; };
int WINAPI WinMain(HINSTANCE,HINSTANCE,LPSTR,int){
  lg=fopen("t.log","w"); freopen("t_stdout.log","w",stdout); freopen("t_stderr.log","w",stderr);
  C con; con.init(false); HANDLE o=GetStdHandle(STD_OUTPUT_HANDLE), in=GetStdHandle(STD_INPUT_HANDLE);
  dump("after init",o);
  for(int i=0;i<300;i++) con.print("line %d\n",i);
  dump("300 lines",o); con.clear(); dump("clear",o); con.print("AFTER\n"); dump("print after clear",o);
  con.print("pending"); con.clear(); dump("clear with text w/o newline",o); con.print("\n"); con.clear();
  // full buffer, cursor on the very last row, coloured text
  for(int i=0;i<1200;i++){ con.color(COLOR_LIGHTRED); con.print("red %d\n",i);} con.print("tail"); dump("buffer overfull, red",o); con.clear(); dump("clear",o); con.reset_color(); con.print("x\n"); con.clear();
  // batch
  con.begin_batch(); con.add_text(COLOR_GREEN,"batch1\n"); con.clear(); con.add_text(COLOR_GREEN,"batch2\n"); con.end_batch(); dump("clear inside a batch",o);
  // clear from another thread while lineedit waits
  CommandHistory h; std::string out; int rc=-9; std::thread t([&]{ rc=con.lineedit("[DFHack]# ",out,h);} );
  Sleep(300); key(in,'A','a'); key(in,'B','b'); Sleep(300); dump("editing 'ab'",o);
  con.clear(); Sleep(100); dump("cleared by other thread",o);
  key(in,'C','c'); Sleep(300); dump("typed 'c' after clear",o);
  con.clear(); con.print("other output\n"); Sleep(100); dump("clear + print from other thread",o);
  key(in,'D','d'); Sleep(200); key(in,VK_RETURN,13); t.join(); fprintf(lg,"lineedit rc=%d out=[%s]\n",rc,out.c_str()); dump("after enter",o);
  // hammer: clears + prints against a waiting/typing lineedit
  std::atomic<bool> stop{false}; std::thread t2([&]{ rc=con.lineedit("[DFHack]# ",out,h);} ); std::thread t3([&]{ while(!stop) con.clear();}); std::thread t4([&]{ int i=0; while(!stop) con.print("p%d\n",i++);});
  DWORD s=GetTickCount(); for(int i=0;i<100;i++){ key(in,'Z','z'); Sleep(5);} Sleep(300); stop=true; t3.join(); t4.join(); key(in,VK_RETURN,13); t2.join(); fprintf(lg,"hammer: rc=%d len=%d ms=%lu\n",rc,(int)out.size(),GetTickCount()-s); dump("after hammer",o);
  s=GetTickCount(); for(int i=0;i<200;i++) con.clear(); fprintf(lg,"200 clears: %lu ms\n",GetTickCount()-s);
  // clear against shutdown
  std::thread t5([&]{ con.lineedit("> ",out,h);} ); std::thread t6([&]{ for(int i=0;i<200;i++) con.clear();}); Sleep(50); con.shutdown(); t6.join(); t5.join(); con.clear(); fprintf(lg,"shutdown ok\n"); fclose(lg); return 0; }
