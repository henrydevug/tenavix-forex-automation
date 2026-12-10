//+------------------------------------------------------------------+
//| BackendSync.mqh - Heartbeat, configuration pull, trade events      |
//| Uses Phase 4 contract. License-key auth (no JWT / no passwords).   |
//+------------------------------------------------------------------+
#property copyright "Tenavix"

#ifndef TENAVIX_BACKEND_SYNC_MQH
#define TENAVIX_BACKEND_SYNC_MQH

#include <Tenavix/API/ApiClient.mqh>
#include <Tenavix/Configuration/ConfigManager.mqh>
#include <Tenavix/Utilities/Logger.mqh>

struct TnxRemoteConfig
{
   bool   loaded;
   bool   automationAllowed;
   bool   liveTradingAuthorized; // must remain false from backend
   bool   demoOnly;
   double riskPercent;
   double maxDailyLossPercent;
   int    maxOpenPositions;
   bool   trailingStopEnabled;
   int    version;
   string licenseStatus;
};

class CTnxBackendSync
{
private:
   CTnxApiClient      m_http;
   CTnxConfigManager *m_cfg;
   CTnxLogger        *m_log;
   string             m_eaInstanceId;
   string             m_eaVersion;
   datetime           m_lastHeartbeat;
   datetime           m_lastConfigPull;
   TnxRemoteConfig    m_remote;
   string             m_recentEventKeys[32];
   int                m_recentEventCount;

   string AccountNumber() const
   {
      return IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN));
   }

   string BaseUrl() const
   {
      if(m_cfg == NULL)
         return "";
      string u = m_cfg.GetConfig().backendBaseUrl;
      // strip trailing slash
      while(StringLen(u) > 0 && StringGetCharacter(u, StringLen(u) - 1) == '/')
         u = StringSubstr(u, 0, StringLen(u) - 1);
      return u;
   }

   bool SeenEventKey(const string key) const
   {
      for(int i = 0; i < m_recentEventCount; i++)
         if(m_recentEventKeys[i] == key)
            return true;
      return false;
   }

   void RememberEventKey(const string key)
   {
      if(StringLen(key) == 0)
         return;
      if(SeenEventKey(key))
         return;
      if(m_recentEventCount < 32)
      {
         m_recentEventKeys[m_recentEventCount++] = key;
         return;
      }
      // ring overwrite oldest
      for(int i = 1; i < 32; i++)
         m_recentEventKeys[i - 1] = m_recentEventKeys[i];
      m_recentEventKeys[31] = key;
   }

public:
   CTnxBackendSync()
      : m_cfg(NULL),
        m_log(NULL),
        m_eaInstanceId(""),
        m_eaVersion("1.0.0-cycle4"),
        m_lastHeartbeat(0),
        m_lastConfigPull(0),
        m_recentEventCount(0)
   {
      m_remote.loaded = false;
      m_remote.automationAllowed = false;
      m_remote.liveTradingAuthorized = false;
      m_remote.demoOnly = true;
      m_remote.riskPercent = 1.0;
      m_remote.maxDailyLossPercent = 3.0;
      m_remote.maxOpenPositions = 3;
      m_remote.trailingStopEnabled = false;
      m_remote.version = 0;
      m_remote.licenseStatus = "unknown";
   }

   void Init(CTnxConfigManager *cfg, CTnxLogger *logger)
   {
      m_cfg = cfg;
      m_log = logger;
      m_http.Init(logger, 8000, 2);
      m_eaInstanceId = IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + "-" +
                       IntegerToString((int)TerminalInfoInteger(TERMINAL_BUILD));
   }

   TnxRemoteConfig GetRemoteConfig() const { return m_remote; }
   bool IsBackendReachable() const { return m_http.IsBackendReachable(); }
   datetime LastHeartbeat() const { return m_lastHeartbeat; }

   //--- POST /api/v1/ea/heartbeat
   bool SendHeartbeat(const string status = "connected")
   {
      if(m_cfg == NULL)
         return false;
      TnxConfig c = m_cfg.GetConfig();
      if(StringLen(c.licenseKey) == 0 || StringLen(BaseUrl()) == 0)
         return false;

      string body = "{"
                    "\"licenseKey\":\"" + m_http.EscapeJson(c.licenseKey) + "\","
                    "\"brokerAccountNumber\":\"" + m_http.EscapeJson(AccountNumber()) + "\","
                    "\"eaInstanceId\":\"" + m_http.EscapeJson(m_eaInstanceId) + "\","
                    "\"status\":\"" + m_http.EscapeJson(status) + "\","
                    "\"terminalInfo\":{"
                    "\"eaVersion\":\"" + m_http.EscapeJson(m_eaVersion) + "\","
                    "\"terminalBuild\":" + IntegerToString((int)TerminalInfoInteger(TERMINAL_BUILD)) + ","
                    "\"tradeMode\":" + IntegerToString((int)AccountInfoInteger(ACCOUNT_TRADE_MODE)) +
                    "}}";

      string url = BaseUrl() + "/api/v1/ea/heartbeat";
      TnxHttpResult res = m_http.PostJson(url, body);
      if(res.ok)
      {
         m_lastHeartbeat = TimeCurrent();
         if(m_log != NULL)
            m_log.Info("Heartbeat OK");
         return true;
      }
      if(m_log != NULL)
         m_log.Warn("Heartbeat failed http=" + IntegerToString(res.httpCode) + " " + m_http.LastErrorText());
      return false;
   }

   //--- GET /api/v1/ea/configuration
   bool PullConfiguration()
   {
      if(m_cfg == NULL)
         return false;
      TnxConfig c = m_cfg.GetConfig();
      if(StringLen(c.licenseKey) == 0 || StringLen(BaseUrl()) == 0)
         return false;

      string url = BaseUrl() + "/api/v1/ea/configuration"
                   + "?licenseKey=" + c.licenseKey
                   + "&brokerAccountNumber=" + AccountNumber();
      // Note: WebRequest may require URL-encoded keys; avoid spaces in keys.
      TnxHttpResult res = m_http.Get(url);
      if(!res.ok)
      {
         if(m_log != NULL)
            m_log.Warn("Config pull failed http=" + IntegerToString(res.httpCode));
         return false;
      }

      // Safety: never trust backend to enable live trading
      bool liveAuth = m_http.JsonBool(res.body, "liveTradingAuthorized", false);
      if(liveAuth)
      {
         if(m_log != NULL)
            m_log.Error("Backend claimed liveTradingAuthorized=true — ignored");
         liveAuth = false;
      }

      m_remote.loaded = true;
      m_remote.automationAllowed = m_http.JsonBool(res.body, "automationAllowed", false);
      m_remote.liveTradingAuthorized = false;
      m_remote.demoOnly = m_http.JsonBool(res.body, "demoOnly", true);
      m_remote.riskPercent = m_http.JsonNumber(res.body, "riskPercent", c.riskPercent);
      m_remote.maxDailyLossPercent = m_http.JsonNumber(res.body, "maxDailyLossPercent", c.maxDailyLossPercent);
      m_remote.maxOpenPositions = (int)m_http.JsonNumber(res.body, "maxOpenPositions", c.maxOpenPositions);
      m_remote.trailingStopEnabled = m_http.JsonBool(res.body, "trailingStopEnabled", c.trailingStopEnabled);
      m_remote.version = (int)m_http.JsonNumber(res.body, "version", 0);
      m_remote.licenseStatus = m_http.JsonString(res.body, "licenseStatus", "unknown");
      m_lastConfigPull = TimeCurrent();

      // Apply only within local safety envelope — never clear emergency stop
      if(!m_cfg.IsEmergencyStop())
      {
         TnxConfig updated = m_cfg.GetConfig();
         // Clamp remote risk to local maximums (cannot loosen beyond inputs without operator)
         if(m_remote.riskPercent > 0 && m_remote.riskPercent <= updated.riskPercent)
            updated.riskPercent = m_remote.riskPercent;
         if(m_remote.maxDailyLossPercent > 0 && m_remote.maxDailyLossPercent <= updated.maxDailyLossPercent)
            updated.maxDailyLossPercent = m_remote.maxDailyLossPercent;
         if(m_remote.maxOpenPositions > 0 && m_remote.maxOpenPositions <= updated.maxOpenPositions)
            updated.maxOpenPositions = m_remote.maxOpenPositions;
         // Do not force automation on from backend
         if(!m_remote.automationAllowed)
            updated.automationEnabled = false;
         m_cfg.SetConfig(updated);
      }

      if(m_log != NULL)
         m_log.Info("Config pull OK automationAllowed=" +
                    (string)m_remote.automationAllowed +
                    " version=" + IntegerToString(m_remote.version));
      return true;
   }

   //--- POST /api/v1/ea/trade-events (idempotent)
   bool SubmitTradeEvent(const string eventType,
                         const string idempotencyKey,
                         const string symbol = "",
                         const string side = "",
                         const double volume = 0,
                         const double entryPrice = 0,
                         const double stopLoss = 0,
                         const double takeProfit = 0,
                         const long brokerTicket = 0,
                         const int brokerRetcode = 0,
                         const string brokerMessage = "")
   {
      if(m_cfg == NULL)
         return false;
      if(SeenEventKey(idempotencyKey))
         return true; // already accepted locally

      TnxConfig c = m_cfg.GetConfig();
      if(StringLen(c.licenseKey) == 0 || StringLen(BaseUrl()) == 0)
         return false;

      string body = "{"
                    "\"licenseKey\":\"" + m_http.EscapeJson(c.licenseKey) + "\","
                    "\"brokerAccountNumber\":\"" + m_http.EscapeJson(AccountNumber()) + "\","
                    "\"idempotencyKey\":\"" + m_http.EscapeJson(idempotencyKey) + "\","
                    "\"eventType\":\"" + m_http.EscapeJson(eventType) + "\","
                    "\"eaInstanceId\":\"" + m_http.EscapeJson(m_eaInstanceId) + "\"";
      if(StringLen(symbol) > 0)
         body += ",\"symbol\":\"" + m_http.EscapeJson(symbol) + "\"";
      if(StringLen(side) > 0)
         body += ",\"side\":\"" + m_http.EscapeJson(side) + "\"";
      if(volume > 0)
         body += ",\"volume\":" + DoubleToString(volume, 8);
      if(entryPrice > 0)
         body += ",\"entryPrice\":" + DoubleToString(entryPrice, 8);
      if(stopLoss > 0)
         body += ",\"stopLoss\":" + DoubleToString(stopLoss, 8);
      if(takeProfit > 0)
         body += ",\"takeProfit\":" + DoubleToString(takeProfit, 8);
      if(brokerTicket > 0)
         body += ",\"brokerTicket\":\"" + IntegerToString((int)brokerTicket) + "\"";
      if(brokerRetcode != 0)
         body += ",\"brokerRetcode\":" + IntegerToString(brokerRetcode);
      if(StringLen(brokerMessage) > 0)
         body += ",\"brokerMessage\":\"" + m_http.EscapeJson(brokerMessage) + "\"";
      body += "}";

      string url = BaseUrl() + "/api/v1/ea/trade-events";
      TnxHttpResult res = m_http.PostJson(url, body);
      if(res.ok)
      {
         RememberEventKey(idempotencyKey);
         if(m_log != NULL)
            m_log.Info("Trade event synced type=" + eventType);
         return true;
      }
      if(m_log != NULL)
         m_log.Warn("Trade event sync failed http=" + IntegerToString(res.httpCode));
      return false;
   }
};

#endif
//+------------------------------------------------------------------+
