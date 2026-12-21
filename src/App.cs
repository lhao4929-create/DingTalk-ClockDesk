using System;
using System.Linq;
using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Markup;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Automation;
using System.Reflection;
using System.Collections.Generic;
using System.Globalization;
using System.Threading.Tasks;
using System.Windows.Threading;

namespace ClockDesk {
partial class Desk:Window {
    public Grid Ui;
    string root;
    internal Settings s;
    bool loading, busy, dirty;
    DateTime month;
    const string Blue="#594EDA", Dark="#202643", Hint="#616C86";
    static Brush B(string color){return (Brush)new BrushConverter().ConvertFromString(color);}
    internal T Get<T>(string id) where T:FrameworkElement {return (T)Ui.FindName(id);}
    Button Btn(string id){return Get<Button>(id);}
    TextBlock Txt(string id){return Get<TextBlock>(id);}
    ComboBox In,Out;
    List<TextBlock> ranges=new List<TextBlock>();
    internal List<TextBox> times=new List<TextBox>();
    static string[] days={"一","二","三","四","五","六","日"};
    public Desk(string path){
        root=path; Title=Product.Title; WindowStartupLocation=WindowStartupLocation.CenterScreen;
        using(var stream=Assembly.GetExecutingAssembly().GetManifestResourceStream("Layout.xaml")){
            Ui=(Grid)XamlReader.Load(stream);
        }
        Content=new Viewbox{Child=Ui,Stretch=Stretch.Uniform};
        Background=Ui.Background;
        double factor=Math.Min(1,Math.Min((SystemParameters.WorkArea.Height-48)/716,(SystemParameters.WorkArea.Width-20)/1096));
        Width=1096*factor+16; Height=716*factor+39; MinWidth=750; MinHeight=522;
        In=Get<ComboBox>("InMinutes"); Out=Get<ComboBox>("OutMinutes");
        In.SelectionChanged+=delegate{UpdateOffset(true);};
        Out.SelectionChanged+=delegate{UpdateOffset(false);};
        Btn("Rand").Click+=delegate{SetMode(true);};
        Btn("Fixed").Click+=delegate{SetMode(false);};
        Btn("Prev").Click+=delegate{month=month.AddMonths(-1);Calendar();};
        Btn("Next").Click+=delegate{month=month.AddMonths(1);Calendar();};
        Btn("Today").Click+=delegate{month=DateTime.Today;Calendar();};
        Btn("Weekend").Click+=delegate{s.Days=new HashSet<int>(new[]{1,2,3,4,5});Calendar();Update(true);};
        Btn("Reload").Click+=delegate{
            if(Discard())try{LoadSettings();}catch(Exception e){Error(e);}
        };
        Btn("Save").Click+=async delegate{
            if(busy)return;
            try{
                busy=true; Ui.IsEnabled=false; Status("正在核对设置并保存…",false);
                var msg=await Task.Run(()=>Store.Save(s,TaskEdit.Prepare));
                LoadSettings(); Status(msg,false);
            }catch(Exception ex){Error(ex);Update(false);}
            finally{busy=false;Ui.IsEnabled=true;}
        };
        InitializeWindowLifetime();
        foreach(string day in days)Get<Panel>("WeekNames").Children.Add(new TextBlock{Text=day,Foreground=B(Hint),FontSize=13,HorizontalAlignment=HorizontalAlignment.Center});
        month=DateTime.Today;
        LoadSettings(); Init();
    }
    bool Discard(){return !dirty || MessageBox.Show(this,"有修改尚未保存，确定放弃这些修改吗？","打卡设置",MessageBoxButton.YesNo,MessageBoxImage.Question)==MessageBoxResult.Yes;}
    void Error(Exception e){if(!IsVisible && tray!=null)RestoreDesk();MessageBox.Show(this,e.Message,"打卡设置",MessageBoxButton.OK,MessageBoxImage.Warning);}
    void Status(string message,bool bad){Txt("Status").Text=message; Txt("Status").Foreground=B(bad?"#B74227":Hint);}
    void LoadSettings(){
        var model=new Settings(root);
        if(model.Plans.Count!=4)throw new Exception("该工具适配当前的四次打卡排班。打卡点数量已变化，请检查配置。");
        s=model; loading=true;
        var panel=Get<Panel>("Slots");panel.Children.Clear(); ranges.Clear();times.Clear();
        foreach(var p in s.Plans) {
            var row=new Grid{Height=50};
            row.Children.Add(new TextBlock{Text=p.Name,FontSize=15,VerticalAlignment=VerticalAlignment.Center,Foreground=B(Dark)});
            var time=new TextBox{Text=p.Time,Width=86,Height=35,FontFamily=new FontFamily("Consolas"),FontSize=19,FontWeight=FontWeights.SemiBold,
                HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Center,VerticalContentAlignment=VerticalAlignment.Center,
                Margin=new Thickness(85,0,0,0),TextAlignment=TextAlignment.Center,Foreground=B(Dark),BorderBrush=B("#CEDCEA"),Background=B("#FAFCFF"),
                MaxLength=5,ToolTip="输入 09:30 或 0930"};
            InputMethod.SetIsInputMethodEnabled(time,false);
            AutomationProperties.SetName(time,p.Name+"计划时间");
            time.GotKeyboardFocus+=delegate{time.Dispatcher.BeginInvoke(DispatcherPriority.Input,new Action(time.SelectAll));};
            time.PreviewMouseLeftButtonDown+=(o,e)=>{if(!time.IsKeyboardFocusWithin){time.Focus();e.Handled=true;}};
            time.TextChanged+=delegate{p.Time=FormatTime(time.Text);Update(true);};
            time.LostKeyboardFocus+=delegate{time.Text=FormatTime(time.Text);};
            time.KeyDown+=(o,e)=>{if(e.Key==Key.Enter)time.MoveFocus(new TraversalRequest(FocusNavigationDirection.Next));};
            row.Children.Add(time);times.Add(time);
            var range=new TextBlock{Margin=new Thickness(204,0,0,0),FontFamily=new FontFamily("Consolas"),FontSize=15,HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Center,Foreground=B("#4B459E")};
            row.Children.Add(range);ranges.Add(range);
            panel.Children.Add(row);
        }
        Modes();Calendar();loading=false;dirty=false;Update(false);
    }
    static string FormatTime(string text){
        string t=text.Trim().Replace('：',':');
        if(t.Length==4 && t[1]==':')return "0"+t;
        if((t.Length==3||t.Length==4) && t.All(char.IsDigit))return t.PadLeft(4,'0').Insert(2,":");
        return t;
    }
    void SetMode(bool random){
        if(random==s.Random)return;
        s.Random=random; Modes();Update(true);
    }
    static void Items(ComboBox c,int seconds,int min,int max){
        c.Items.Clear();
        foreach(int sec in Enumerable.Range(min,max-min+1).Select(i=>i*60).Concat(new[]{seconds}).Distinct().OrderBy(i=>i)){
            var item=new ComboBoxItem{Content=sec%60==0?sec/60+" 分钟":sec+" 秒",Tag=sec};
            c.Items.Add(item); if(sec==seconds)c.SelectedItem=item;
        }
    }
    void Modes(){
        loading=true;
        Select(Btn("Rand"),s.Random);Select(Btn("Fixed"),!s.Random);
        Txt("InText").Text=s.Random?"上班最多提前":"上班固定提前";
        Txt("OutText").Text=s.Random?"下班最多延后":"下班时间";
        Out.Visibility=s.Random?Visibility.Visible:Visibility.Collapsed;
        Txt("OutFixed").Visibility=s.Random?Visibility.Collapsed:Visibility.Visible;
        Txt("OutFixed").Text="按计划执行";
        Txt("Rule").Text=s.Random?"上班随机提前 5 秒至所选时长，下班随机延后 0 秒至所选时长。每次打卡单独随机。":
            "固定模式沿用原脚本的 "+s.Offset+" 秒点击偏移。上方显示预计点击时间，实际时间受电脑和网络状态影响。";
        Items(In,s.Random?s.Early:s.Plans.First(x=>x.Arrival).Early,s.Random?1:0,s.Random?20:10);
        Items(Out,s.Late,1,Math.Max(1,(s.Window-91)/60));
        loading=false;
    }
    void UpdateOffset(bool incoming){
        if(loading)return;
        var item=(ComboBoxItem)(incoming?In:Out).SelectedItem;
        if(item==null)return;
        if(!s.Random){foreach(var p in s.Plans.Where(p=>p.Arrival))p.Early=(int)item.Tag;}
        else if(incoming)s.Early=(int)item.Tag;
        else s.Late=(int)item.Tag;
        Update(true);
    }
    void Update(bool changed){
        if(loading)return;
        if(changed)dirty=true;
        string error=null;
        for(int i=0;i<times.Count;i++){
            var p=s.Plans[i];
            try{
                p.Calculate(s.Random,s.Early,s.Late,s.Offset,s.Prep,s.Window);
                ranges[i].Text=Plan.At(p.First)+(p.First==p.Last?"":" – "+Plan.At(p.Last));
                times[i].BorderBrush=B("#CEDCEA");
            }catch(Exception ex){
                times[i].BorderBrush=B("#B74227");ranges[i].Text="—";if(error==null)error=ex.Message;
            }
        }
        if(error==null)try{s.Calculate();}catch(Exception ex){error=ex.Message;}
        Btn("Save").IsEnabled=error==null&&dirty;
        Status(error??(dirty?"有改动尚未保存。保存时将自动备份原配置。":"已读取当前配置。选中的休息日会自动跳过打卡。"),error!=null);
    }
    static void Select(Button b,bool on){
        b.Background=B(on?Blue:"#F2F6FB"); b.Foreground=B(on?"White":Dark);b.BorderBrush=Brushes.Transparent;
    }
    void Calendar(){
        var week=Get<Panel>("Week");week.Children.Clear();
        for(int i=0;i<7;i++){
            int d=(i+1)%7;
            var b=new Button{Content="周"+days[i],FontSize=13,Margin=new Thickness(2,0,2,0),Padding=new Thickness(0)};
            Select(b,!s.Days.Contains(d));
            b.ToolTip=s.Days.Contains(d)?"点击设为每周休息":"点击恢复为工作日";
            b.Click+=delegate{if(!s.Days.Remove(d))s.Days.Add(d);Calendar();Update(true);};
            week.Children.Add(b);
        }
        Txt("Month").Text=month.ToString("yyyy 年 M 月",CultureInfo.InvariantCulture);
        var grid=Get<Panel>("Dates");grid.Children.Clear();
        var one=new DateTime(month.Year,month.Month,1);
        int offset=((int)one.DayOfWeek+6)%7;
        int count=0;
        for(int i=0;i<42;i++){
            var d=one.AddDays(i-offset);
            if(d.Month!=month.Month){grid.Children.Add(new Border());continue;}
            var key=Settings.Day(d);
            bool single=s.Holidays.Contains(key),rest=s.Rest(d);
            if(rest)count++;
            var b=new Button{Content=d.Day.ToString(),Margin=new Thickness(2,2,2,2),Padding=new Thickness(0),
                Background=B(single?Blue:rest?"#EDEDFC":"White"),Foreground=B(single?"White":rest?"#365886":Dark),
                BorderBrush=d==DateTime.Today?B(single?"#112B57":Blue):Brushes.Transparent,BorderThickness=new Thickness(1.5),
                ToolTip=key+(single?" 单独休息，点击取消":rest?" 每周休息，点击另设为单独休息":s.Extra.Contains(key)?" 补班，点击设为休息":" 工作日，点击设为休息")};
            AutomationProperties.SetName(b,(string)b.ToolTip);
            b.Click+=delegate{if(!s.Holidays.Remove(key))s.Holidays.Add(key);Calendar();Update(true);};
            grid.Children.Add(b);
        }
        Txt("Summary").Text="本月休息 "+count+" 天     ·     工作 "+(DateTime.DaysInMonth(month.Year,month.Month)-count)+" 天";
    }
}
class App{
    [STAThread]static void Main(){
        try{DesktopHost.Run(Settings.DefaultRoot,false);}
        catch(Exception e){MessageBox.Show("无法打开打卡设置。\n"+e.Message+"\n"+Settings.DefaultRoot,Product.Title,MessageBoxButton.OK,MessageBoxImage.Error);}
    }
}
}

