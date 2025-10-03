//+------------------------------------------------------------------+
//|  EA_XAU_StochMACD_Risk.mq5                                       |
//|  Example EA for XAUUSD on MT5 (Exness-friendly)                   |
//|  - Stoch cross + MACD filter                                      |
//|  - Risk-based lot sizing                                          |
//|  - One position per direction                                     |
//+------------------------------------------------------------------+
#property strict
#include <Trade/Trade.mqh>
CTrade trade;

//=== Inputs ===
input double   InpRiskPercent      = 1.0;     // % ของ Balance ต่อ 1 ออเดอร์
input int      InpSL_Points        = 3000;    // ระยะ SL (points)
input int      InpTP_Points        = 9000;    // ระยะ TP (points)
input int      InpMaxSpreadPoints  = 150;     // สเปรดสูงสุด (points)
input ulong    InpMagic            = 66001;   // Magic number
// Stoch
input int      Kperiod             = 8;
input int      Dperiod             = 3;
input int      Slowing             = 3;
input int      StochBuyLevel       = 20;
input int      StochSellLevel      = 80;
// MACD
input int      FastEMA             = 12;
input int      SlowEMA             = 26;
input int      SignalSMA           = 9;

// Trailing (Swing-based)
input bool     InpUseSwingTrailing     = true;   // ใช้ Swing Trailing หรือไม่
input int      InpTrailActivatePoints  = 1500;   // เริ่ม Trailing เมื่อกำไรถึง (points)
input int      InpSwingLeft            = 2;      // ซ้ายของสวิง (จำนวนแท่ง)
input int      InpSwingRight           = 2;      // ขวาของสวิง (จำนวนแท่ง)

//=== Globals ===
MqlTick       tick;
datetime      lastBarTime = 0;

//--- Utilities
bool NewBar() {
   datetime t = iTime(_Symbol, _Period, 0);
   if(t != lastBarTime) { lastBarTime = t; return true; }
   return false;
}

bool MarketOK() {
   if(!SymbolInfoTick(_Symbol, tick)) return false;
   int spreadPts = (int) ( (SymbolInfoInteger(_Symbol, SYMBOL_SPREAD)) );
   // บางโบรกให้ SPREAD เป็น points อยู่แล้ว; เผื่อกรณีคำนวณจากราคา:
   if(spreadPts<=0) {
      double p = _Point;
      spreadPts = (int)MathRound( (tick.ask - tick.bid)/p );
   }
   return (spreadPts <= InpMaxSpreadPoints);
}

bool HasOpenPosition(int dir) { // dir: 1=BUY, -1=SELL
   for(int i=PositionsTotal()-1;i>=0;i--){
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket)){
         if(PositionGetString(POSITION_SYMBOL)==_Symbol && PositionGetInteger(POSITION_MAGIC)==(long)InpMagic){
            long type = PositionGetInteger(POSITION_TYPE);
            if((dir==1 && type==POSITION_TYPE_BUY) || (dir==-1 && type==POSITION_TYPE_SELL)) return true;
         }
      }
   }
   return false;
}

double ClampLot(double lot){
   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   lot = MathMax(minLot, MathMin(maxLot, lot));
   // ปัดตาม step
   return MathFloor(lot/step)*step;
}

double CalcLotByRisk(int sl_points) {
   double bal        = AccountInfoDouble(ACCOUNT_BALANCE);
   double risk_money = bal * (InpRiskPercent/100.0);

   double tick_val   = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tick_size  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double point      = _Point;

   if(tick_val<=0 || tick_size<=0 || point<=0) return SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);

   // มูลค่าต่อ 1 point ต่อ 1 lot
   double value_per_point_per_lot = tick_val * (point / tick_size);
   double risk_per_lot = sl_points * value_per_point_per_lot;
   if(risk_per_lot<=0) return SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);

   double lot = risk_money / risk_per_lot;
   return ClampLot(lot);
}

bool EnsureStopsDistance(double &sl, double &tp, int type){
   int    stopLevel   = (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL); // in points
   int    freezeLevel = (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   int    req = MathMax(stopLevel, freezeLevel);

   if(req<=0) return true;

   double p = _Point;
   if(type==ORDER_TYPE_BUY){
      if((tick.ask - sl) < req*p)  sl = tick.ask - req*p;
      if((tp - tick.ask) < req*p)  tp = tick.ask + req*p;
   }else if(type==ORDER_TYPE_SELL){
      if((sl - tick.bid) < req*p)  sl = tick.bid + req*p;
      if((tick.bid - tp) < req*p)  tp = tick.bid - req*p;
   }
   return true;
}

//--- Swing detection helpers
bool FindLastSwingLow(int left, int right, int maxScanBars, double &swingLow){
   swingLow = 0.0;
   int bars = Bars(_Symbol, _Period);
   if(bars <= left + right + 2) return false;
   int start = 1 + right; // เริ่มจากแท่งปิดล่าสุดด้านขวาของสวิง
   int limit = MathMin(start + maxScanBars, bars - 1 - left);
   for(int i = start; i <= limit; i++){
      double center = iLow(_Symbol, _Period, i);
      bool ok = true;
      for(int j=1; j<=left && ok; j++){
         if(!(center < iLow(_Symbol, _Period, i + j))) ok = false;
      }
      for(int j=1; j<=right && ok; j++){
         if(!(center <= iLow(_Symbol, _Period, i - j))) ok = false;
      }
      if(ok){
         swingLow = center;
         return true;
      }
   }
   return false;
}

bool FindLastSwingHigh(int left, int right, int maxScanBars, double &swingHigh){
   swingHigh = 0.0;
   int bars = Bars(_Symbol, _Period);
   if(bars <= left + right + 2) return false;
   int start = 1 + right;
   int limit = MathMin(start + maxScanBars, bars - 1 - left);
   for(int i = start; i <= limit; i++){
      double center = iHigh(_Symbol, _Period, i);
      bool ok = true;
      for(int j=1; j<=left && ok; j++){
         if(!(center > iHigh(_Symbol, _Period, i + j))) ok = false;
      }
      for(int j=1; j<=right && ok; j++){
         if(!(center >= iHigh(_Symbol, _Period, i - j))) ok = false;
      }
      if(ok){
         swingHigh = center;
         return true;
      }
   }
   return false;
}

void DoSwingTrailing(){
   if(!InpUseSwingTrailing) return;
   if(!SymbolInfoTick(_Symbol, tick)) return;

   double p = _Point;
   int maxScanBars = 300; // จำกัดระยะสแกนสวิง

   for(int i=PositionsTotal()-1; i>=0; i--){
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagic) continue;

      long   type     = PositionGetInteger(POSITION_TYPE);
      double price    = PositionGetDouble(POSITION_PRICE_OPEN);
      double slCur    = PositionGetDouble(POSITION_SL);
      double tpCur    = PositionGetDouble(POSITION_TP);

      // กำไรปัจจุบันเป็น points
      double profitPts = 0.0;
      if(type == POSITION_TYPE_BUY)  profitPts = (tick.bid - price) / p;
      if(type == POSITION_TYPE_SELL) profitPts = (price - tick.ask) / p;
      if(profitPts < InpTrailActivatePoints) continue; // ยังไม่ถึงเงื่อนไขเริ่ม Trailing

      if(type == POSITION_TYPE_BUY){
         double swingLow;
         if(!FindLastSwingLow(InpSwingLeft, InpSwingRight, maxScanBars, swingLow)) continue;
         double slNew = swingLow;
         // ปรับให้ตรงตามข้อกำหนด stop/freeze level โดยไม่เปลี่ยน TP เดิม
         double tmpSL = slNew, tmpTP = tpCur;
         EnsureStopsDistance(tmpSL, tmpTP, ORDER_TYPE_BUY);
         // อัปเดตเฉพาะเมื่อ SL ดีขึ้น (สูงขึ้น) และยังต่ำกว่าราคา
         if(slCur <= 0.0 || tmpSL > slCur + p){
            if(tmpSL < tick.bid){
               if(!trade.PositionModify(_Symbol, NormalizeDouble(tmpSL, (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS)), tpCur)){
                  Print("Trailing modify BUY failed: ", GetLastError());
               }
            }
         }
      }else if(type == POSITION_TYPE_SELL){
         double swingHigh;
         if(!FindLastSwingHigh(InpSwingLeft, InpSwingRight, maxScanBars, swingHigh)) continue;
         double slNew = swingHigh;
         double tmpSL = slNew, tmpTP = tpCur;
         EnsureStopsDistance(tmpSL, tmpTP, ORDER_TYPE_SELL);
         // อัปเดตเฉพาะเมื่อ SL ดีขึ้น (ต่ำลง) และยังสูงกว่าราคา
         if(slCur <= 0.0 || tmpSL < slCur - p){
            if(tmpSL > tick.ask){
               if(!trade.PositionModify(_Symbol, NormalizeDouble(tmpSL, (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS)), tpCur)){
                  Print("Trailing modify SELL failed: ", GetLastError());
               }
            }
         }
      }
   }
}

void OpenTrade(int dir){
   if(!SymbolInfoTick(_Symbol, tick)) return;

   int    slp = InpSL_Points;
   int    tpp = InpTP_Points;
   double p   = _Point;

   double lot = CalcLotByRisk(slp);
   if(lot<=0) return;

   MqlTradeRequest  req;
   MqlTradeResult   res;
   ZeroMemory(req);
   ZeroMemory(res);

   req.action   = TRADE_ACTION_DEAL;
   req.symbol   = _Symbol;
   req.magic    = InpMagic;
   req.deviation= 20; // slippage (points-ish)

   if(dir>0){ // BUY
      double sl = tick.ask - slp*p;
      double tp = tick.ask + tpp*p;
      EnsureStopsDistance(sl, tp, ORDER_TYPE_BUY);

      req.type   = ORDER_TYPE_BUY;
      req.price  = tick.ask;
      req.sl     = NormalizeDouble(sl, (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS));
      req.tp     = NormalizeDouble(tp, (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS));
      req.volume = lot;
      req.comment= "EA_XAU_StochMACD_Risk BUY";
   }else{     // SELL
      double sl = tick.bid + slp*p;
      double tp = tick.bid - tpp*p;
      EnsureStopsDistance(sl, tp, ORDER_TYPE_SELL);

      req.type   = ORDER_TYPE_SELL;
      req.price  = tick.bid;
      req.sl     = NormalizeDouble(sl, (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS));
      req.tp     = NormalizeDouble(tp, (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS));
      req.volume = lot;
      req.comment= "EA_XAU_StochMACD_Risk SELL";
   }

   if(!OrderSend(req, res)){
      Print("OrderSend failed: ", GetLastError());
   }else{
      if(res.retcode!=10009 && res.retcode!=10008) // TRADE_RETCODE_DONE / PLACED
         Print("Trade not executed, retcode=", res.retcode);
      else
         Print("Opened ticket=", res.order, " vol=", req.volume, " @", req.price);
   }
}

int OnInit(){
   trade.SetExpertMagicNumber((long)InpMagic);
   return(INIT_SUCCEEDED);
}

void OnTick(){
   if(!MarketOK()) return;
   if(!NewBar())   return;

   //--- Indicators (shift=1 เพื่อหลีกเลี่ยงสัญญาณบนแท่งกำลังวิ่ง)
   int shift = 1;
   double k_now  = iStochastic(_Symbol, _Period, Kperiod, Dperiod, Slowing, MODE_STOCHLOWHIGH, STO_LOWHIGH, MODE_MAIN, shift);
   double d_now  = iStochastic(_Symbol, _Period, Kperiod, Dperiod, Slowing, MODE_STOCHLOWHIGH, STO_LOWHIGH, MODE_SIGNAL, shift);
   double k_prev = iStochastic(_Symbol, _Period, Kperiod, Dperiod, Slowing, MODE_STOCHLOWHIGH, STO_LOWHIGH, MODE_MAIN, shift+1);
   double d_prev = iStochastic(_Symbol, _Period, Kperiod, Dperiod, Slowing, MODE_STOCHLOWHIGH, STO_LOWHIGH, MODE_SIGNAL, shift+1);

   double macd_main   = iMACD(_Symbol, _Period, FastEMA, SlowEMA, SignalSMA, PRICE_CLOSE, MODE_MAIN,   shift);
   double macd_signal = iMACD(_Symbol, _Period, FastEMA, SlowEMA, SignalSMA, PRICE_CLOSE, MODE_SIGNAL, shift);

   bool stochCrossUp   = (k_prev<d_prev) && (k_now>d_now) && (k_now<StochBuyLevel);
   bool stochCrossDown = (k_prev>d_prev) && (k_now<d_now) && (k_now>StochSellLevel);
   bool macdUp         = (macd_main > macd_signal);
   bool macdDown       = (macd_main < macd_signal);

   //--- Buy
   if(stochCrossUp && macdUp && !HasOpenPosition(1)){
      OpenTrade(+1);
   }
   //--- Sell
   if(stochCrossDown && macdDown && !HasOpenPosition(-1)){
      OpenTrade(-1);
   }

   //--- Swing Trailing on new bar
   DoSwingTrailing();
}
