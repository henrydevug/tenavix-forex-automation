//+------------------------------------------------------------------+
//| ApiClient.mqh - Low-level HTTP JSON client via WebRequest          |
//| DEMO-safe. Never logs secrets. Never sends broker passwords.       |
//+------------------------------------------------------------------+
#property copyright "Tenavix"

#ifndef TENAVIX_API_CLIENT_MQH
#define TENAVIX_API_CLIENT_MQH

#include <Tenavix/Utilities/Logger.mqh>

struct TnxHttpResult
{
   int    httpCode;      // -1 = transport error
   int    lastError;     // GetLastError when httpCode == -1
   string body;
   bool   ok;            // true if 2xx
};

class CTnxApiClient
{
private:
   CTnxLogger *m_log;
   int         m_timeoutMs;
   int         m_maxRetries;
   datetime    m_lastSuccess;
   datetime    m_lastFailure;
   string      m_lastErrorText;
   bool        m_backendReachable;

public:
   CTnxApiClient()
      : m_log(NULL),
        m_timeoutMs(8000),
        m_maxRetries(2),
        m_lastSuccess(0),
        m_lastFailure(0),
        m_lastErrorText(""),
        m_backendReachable(false) {}

   void Init(CTnxLogger *logger, const int timeoutMs = 8000, const int maxRetries = 2)
   {
      m_log = logger;
      m_timeoutMs = (timeoutMs < 1000 ? 1000 : timeoutMs);
      m_maxRetries = (maxRetries < 0 ? 0 : maxRetries);
   }

   bool IsBackendReachable() const { return m_backendReachable; }
   datetime LastSuccess() const { return m_lastSuccess; }
   datetime LastFailure() const { return m_lastFailure; }
   string LastErrorText() const { return m_lastErrorText; }

   string EscapeJson(const string s) const
   {
      string r = s;
      StringReplace(r, "\\", "\\\\");
      StringReplace(r, "\"", "\\\"");
      StringReplace(r, "\n", "\\n");
      StringReplace(r, "\r", "\\r");
      return r;
   }

   bool JsonBool(const string body, const string key, const bool defaultValue = false) const
   {
      string k1 = "\"" + key + "\":true";
      string k2 = "\"" + key + "\": true";
      if(StringFind(body, k1) >= 0 || StringFind(body, k2) >= 0)
         return true;
      string k3 = "\"" + key + "\":false";
      string k4 = "\"" + key + "\": false";
      if(StringFind(body, k3) >= 0 || StringFind(body, k4) >= 0)
         return false;
      return defaultValue;
   }

   double JsonNumber(const string body, const string key, const double defaultValue = 0.0) const
   {
      string needle = "\"" + key + "\":";
      int p = StringFind(body, needle);
      if(p < 0)
         return defaultValue;
      p += StringLen(needle);
      while(p < StringLen(body) && (StringGetCharacter(body, p) == ' ' || StringGetCharacter(body, p) == '\t'))
         p++;
      string num = "";
      while(p < StringLen(body))
      {
         ushort c = StringGetCharacter(body, p);
         if((c >= '0' && c <= '9') || c == '.' || c == '-' || c == '+')
         {
            num += CharToString((uchar)c);
            p++;
         }
         else
            break;
      }
      if(StringLen(num) == 0)
         return defaultValue;
      return StringToDouble(num);
   }

   string JsonString(const string body, const string key, const string defaultValue = "") const
   {
      string needle = "\"" + key + "\":\"";
      int p = StringFind(body, needle);
      if(p < 0)
         return defaultValue;
      p += StringLen(needle);
      string out = "";
      while(p < StringLen(body))
      {
         ushort c = StringGetCharacter(body, p);
         if(c == '\\')
         {
            p++;
            if(p < StringLen(body))
               out += CharToString((uchar)StringGetCharacter(body, p));
            p++;
            continue;
         }
         if(c == '"')
            break;
         out += CharToString((uchar)c);
         p++;
      }
      return out;
   }

   //--- POST JSON; retries only on transport failure or 5xx/429
   TnxHttpResult PostJson(const string url, const string jsonBody)
   {
      TnxHttpResult res;
      res.httpCode = -1;
      res.lastError = 0;
      res.body = "";
      res.ok = false;

      for(int attempt = 0; attempt <= m_maxRetries; attempt++)
      {
         uchar post[];
         uchar result[];
         string responseHeaders;
         StringToCharArray(jsonBody, post, 0, WHOLE_ARRAY, CP_UTF8);
         string headers = "Content-Type: application/json\r\n";
         ResetLastError();
         int code = WebRequest("POST", url, headers, m_timeoutMs, post, result, responseHeaders);
         if(code == -1)
         {
            res.lastError = GetLastError();
            res.httpCode = -1;
            res.body = "";
            res.ok = false;
            m_lastFailure = TimeCurrent();
            m_backendReachable = false;
            m_lastErrorText = "WebRequest transport err=" + IntegerToString(res.lastError);
            if(m_log != NULL)
               m_log.Warn(m_lastErrorText + " attempt=" + IntegerToString(attempt + 1));
            if(attempt < m_maxRetries)
               Sleep(200 * (attempt + 1));
            continue;
         }
         res.httpCode = code;
         res.body = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
         res.ok = (code >= 200 && code < 300);
         if(res.ok)
         {
            m_lastSuccess = TimeCurrent();
            m_backendReachable = true;
            m_lastErrorText = "";
            return res;
         }
         m_lastFailure = TimeCurrent();
         m_lastErrorText = "HTTP " + IntegerToString(code);
         // Retry only transient statuses
         if((code == 429 || code >= 500) && attempt < m_maxRetries)
         {
            Sleep(250 * (attempt + 1));
            continue;
         }
         return res;
      }
      return res;
   }

   TnxHttpResult Get(const string url)
   {
      TnxHttpResult res;
      res.httpCode = -1;
      res.lastError = 0;
      res.body = "";
      res.ok = false;

      for(int attempt = 0; attempt <= m_maxRetries; attempt++)
      {
         uchar result[];
         uchar data[];
         ArrayResize(data, 0);
         string responseHeaders;
         ResetLastError();
         int code = WebRequest("GET", url, "", m_timeoutMs, data, result, responseHeaders);
         if(code == -1)
         {
            res.lastError = GetLastError();
            res.httpCode = -1;
            m_lastFailure = TimeCurrent();
            m_backendReachable = false;
            m_lastErrorText = "WebRequest GET transport err=" + IntegerToString(res.lastError);
            if(m_log != NULL)
               m_log.Warn(m_lastErrorText);
            if(attempt < m_maxRetries)
               Sleep(200 * (attempt + 1));
            continue;
         }
         res.httpCode = code;
         res.body = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
         res.ok = (code >= 200 && code < 300);
         if(res.ok)
         {
            m_lastSuccess = TimeCurrent();
            m_backendReachable = true;
            m_lastErrorText = "";
         }
         else
         {
            m_lastFailure = TimeCurrent();
            m_lastErrorText = "HTTP " + IntegerToString(code);
         }
         if(!res.ok && (code == 429 || code >= 500) && attempt < m_maxRetries)
         {
            Sleep(250 * (attempt + 1));
            continue;
         }
         return res;
      }
      return res;
   }
};

#endif
//+------------------------------------------------------------------+
