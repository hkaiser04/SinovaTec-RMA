// Fernwartung-Dienst für Windows.
//
// Aufgabe: Den Agenten (fernwartung.exe --agent) in der Sitzung des angemeldeten Benutzers starten und am
// Laufen halten. Der Agent läuft MIT DEN RECHTEN DES BENUTZERS, nicht als SYSTEM. Der Dienst selbst nimmt
// keine Netzwerkverbindungen an und enthält keine Fernzugriffslogik.
//
// Bekannte Grenzen: Anmeldebildschirm, Sperrbildschirm und UAC-Fenster (sichere Desktops) sind nicht
// abgedeckt; dort läuft kein Agent. Ohne angemeldeten Benutzer ist das Gerät nicht erreichbar.
//
// Aufruf (durch den Dienst-Manager):  fernwartung_service.exe "<Pfad zu fernwartung.exe>"
// Bauen: build.bat (Visual Studio "x64 Native Tools Command Prompt"). Installieren: install_service.ps1.

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <wtsapi32.h>
#include <userenv.h>

#include <cstdio>
#include <string>

#pragma comment(lib, "wtsapi32.lib")
#pragma comment(lib, "userenv.lib")
#pragma comment(lib, "advapi32.lib")

static const wchar_t* kServiceName = L"FernwartungAgent";
static const DWORD kNoSession = 0xFFFFFFFF;

static SERVICE_STATUS_HANDLE g_statusHandle = nullptr;
static SERVICE_STATUS g_status = {};
static HANDLE g_stopEvent = nullptr;
static HANDLE g_wakeEvent = nullptr;
static std::wstring g_agentPath;

static void SetState(DWORD state, DWORD exitCode = NO_ERROR) {
  g_status.dwServiceType = SERVICE_WIN32_OWN_PROCESS;
  g_status.dwCurrentState = state;
  g_status.dwWin32ExitCode = exitCode;
  g_status.dwControlsAccepted =
      (state == SERVICE_START_PENDING || state == SERVICE_STOP_PENDING)
          ? 0
          : (SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN | SERVICE_ACCEPT_SESSIONCHANGE);
  g_status.dwWaitHint = (state == SERVICE_STOP_PENDING) ? 10000 : 0;
  SetServiceStatus(g_statusHandle, &g_status);
}

static DWORD WINAPI ControlHandler(DWORD control, DWORD, LPVOID, LPVOID) {
  switch (control) {
    case SERVICE_CONTROL_STOP:
    case SERVICE_CONTROL_SHUTDOWN:
      SetState(SERVICE_STOP_PENDING);
      SetEvent(g_stopEvent);
      return NO_ERROR;
    case SERVICE_CONTROL_SESSIONCHANGE:
      SetEvent(g_wakeEvent);  // An-/Abmeldung, Benutzerwechsel: sofort neu prüfen
      return NO_ERROR;
    case SERVICE_CONTROL_INTERROGATE:
      return NO_ERROR;
    default:
      return ERROR_CALL_NOT_IMPLEMENTED;
  }
}

// Startet den Agenten mit dem Token des angemeldeten Benutzers in dessen Sitzung.
static bool LaunchInSession(DWORD sessionId, PROCESS_INFORMATION& pi) {
  HANDLE token = nullptr;
  if (!WTSQueryUserToken(sessionId, &token)) return false;  // niemand angemeldet

  LPVOID env = nullptr;
  if (!CreateEnvironmentBlock(&env, token, FALSE)) env = nullptr;

  std::wstring cmd = L"\"" + g_agentPath + L"\" --agent";
  const size_t slash = g_agentPath.find_last_of(L"\\/");
  const std::wstring dir = (slash == std::wstring::npos) ? L"" : g_agentPath.substr(0, slash);

  STARTUPINFOW si = {};
  si.cb = sizeof(si);
  si.lpDesktop = const_cast<LPWSTR>(L"winsta0\\default");

  ZeroMemory(&pi, sizeof(pi));
  const BOOL ok = CreateProcessAsUserW(token, nullptr, &cmd[0], nullptr, nullptr, FALSE,
                                       CREATE_UNICODE_ENVIRONMENT, env,
                                       dir.empty() ? nullptr : dir.c_str(), &si, &pi);
  if (env) DestroyEnvironmentBlock(env);
  CloseHandle(token);
  return ok != FALSE;
}

static void CloseProcess(PROCESS_INFORMATION& pi) {
  if (pi.hThread) CloseHandle(pi.hThread);
  if (pi.hProcess) CloseHandle(pi.hProcess);
  ZeroMemory(&pi, sizeof(pi));
}

static void StopProcess(PROCESS_INFORMATION& pi) {
  if (!pi.hProcess) return;
  TerminateProcess(pi.hProcess, 0);
  WaitForSingleObject(pi.hProcess, 5000);
  CloseProcess(pi);
}

static void WorkerLoop() {
  PROCESS_INFORMATION pi = {};
  DWORD agentSession = kNoSession;
  ULONGLONG lastStart = 0;
  ULONGLONG nextAllowed = 0;
  HANDLE waits[2] = {g_stopEvent, g_wakeEvent};

  for (;;) {
    const DWORD session = WTSGetActiveConsoleSessionId();
    bool running = pi.hProcess && WaitForSingleObject(pi.hProcess, 0) == WAIT_TIMEOUT;

    if (pi.hProcess && !running) {
      // Agent hat sich beendet (nicht eingerichtet, Absturz, Abmeldung): nicht im Takt neu starten
      DWORD code = 0;
      GetExitCodeProcess(pi.hProcess, &code);
      CloseProcess(pi);
      const ULONGLONG now = GetTickCount64();
      const bool quick = (now - lastStart) < 30000;
      nextAllowed = now + ((quick || code == 0) ? 60000 : 10000);
    }

    if (running && session != agentSession) {
      StopProcess(pi);  // anderer Benutzer an der Konsole
      running = false;
      nextAllowed = 0;
    }

    if (!running && session != kNoSession && GetTickCount64() >= nextAllowed) {
      if (LaunchInSession(session, pi)) {
        agentSession = session;
        lastStart = GetTickCount64();
      } else {
        nextAllowed = GetTickCount64() + 5000;
      }
    }

    const DWORD w = WaitForMultipleObjects(2, waits, FALSE, 5000);
    if (w == WAIT_OBJECT_0) break;  // Dienst wird beendet
  }
  StopProcess(pi);
}

static void WINAPI ServiceMain(DWORD, LPWSTR*) {
  g_statusHandle = RegisterServiceCtrlHandlerExW(kServiceName, ControlHandler, nullptr);
  if (!g_statusHandle) return;
  SetState(SERVICE_START_PENDING);

  if (GetFileAttributesW(g_agentPath.c_str()) == INVALID_FILE_ATTRIBUTES) {
    SetState(SERVICE_STOPPED, ERROR_FILE_NOT_FOUND);
    return;
  }
  g_stopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  g_wakeEvent = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (!g_stopEvent || !g_wakeEvent) {
    SetState(SERVICE_STOPPED, GetLastError());
    return;
  }
  SetState(SERVICE_RUNNING);
  WorkerLoop();
  CloseHandle(g_stopEvent);
  CloseHandle(g_wakeEvent);
  SetState(SERVICE_STOPPED);
}

int wmain(int argc, wchar_t** argv) {
  if (argc < 2) {
    fwprintf(stderr, L"Aufruf: fernwartung_service.exe \"<Pfad zu fernwartung.exe>\"\n"
                     L"(wird vom Dienst-Manager gestartet, siehe install_service.ps1)\n");
    return 2;
  }
  g_agentPath = argv[1];
  wchar_t name[] = L"FernwartungAgent";
  SERVICE_TABLE_ENTRYW table[] = {{name, ServiceMain}, {nullptr, nullptr}};
  if (!StartServiceCtrlDispatcherW(table)) return static_cast<int>(GetLastError());
  return 0;
}
