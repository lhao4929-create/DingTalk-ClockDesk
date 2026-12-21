using System;
using System.IO;
using System.Diagnostics;
using System.Linq;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using System.Windows.Media;
using System.Threading.Tasks;
using System.Globalization;
using System.Windows.Automation;
using Shape=System.Windows.Shapes.Path;

namespace ClockDesk {
partial class Desk {
    readonly DispatcherTimer timer=new DispatcherTimer {Interval=TimeSpan.FromSeconds(10)};
    readonly string[] pages={"今日概览","打卡记录","排班设置"};
    readonly string[] tone={"#646F87","#087B5C","#9E6108","#BD3C4E","#4940C4"};
    readonly string[] tint={"#F0F2F7","#DFF7EE","#FFF2D6","#FFE8EB","#EDEBFF"};
    readonly string[] icons={
        "M2,3 H9 V10 H2Z M14,3 H21 V10 H14Z M2,14 H9 V21 H2Z M14,14 H21 V21 H14Z",
        "M3,11 A9,9 0 1 1 5,18 M3,5 V11 H9 M12,7 V12 L16,14",
        "M4,5 H20 Q22,5 22,7 V19 Q22,21 20,21 H4 Q2,21 2,19 V7 Q2,5 4,5 M2,10 H22 M7,2 V7 M17,2 V7 M7,15 L10,18 16,13",
        "M5,2 H15 L20,7 V22 H5 Z M14,2 V8 H20 M9,12 H16 M9,16 H15",
        "M4,3 H20 Q22,3 22,5 V19 Q22,21 20,21 H4 Q2,21 2,19 V5 Q2,3 4,3 M2,17 L9,10 14,15 17,12 22,17 M15,7 A1.2,1.2 0 1 0 17.4,7 A1.2,1.2 0 1 0 15,7",
        "M2,17 H22 M5,21 H19 M6,17 A6,6 0 1 1 18,17 M12,2 V7 M9,5 L12,2 15,5 M2,9 L4,11 M20,11 L22,9",
        "M17,12 A5,5 0 1 0 7,12 A5,5 0 1 0 17,12 M12,1 V4 M12,20 V23 M1,12 H4 M20,12 H23 M4,4 L6,6 M18,18 L20,20 M4,20 L6,18 M18,6 L20,4",
        "M7,12 A5,5 0 1 1 16,10 M11,1 V3 M2,10 H4 M4,3 L6,5 M17,5 L19,3 M7,21 A4,4 0 1 1 9,14 A6,6 0 0 1 20,15 A3,3 0 0 1 19,21Z",
        "M20,15 A9,9 0 1 1 9,3 A9,9 0 0 0 20,15 M17,2 V8 M14,5 H20"
    };
    int page,weekOffset;
    bool refreshing,stopped,refreshAgain;
    string displayed;
    Snapshot last;
    Panel Area(string key){return Get<Panel>(key);}
    static Thickness Pad(double x,double y){return new Thickness(x,y,x,y);}
    static TextBlock Label(string value,int size,string color,bool bold=false){
        return new TextBlock { Text=value, FontSize=size, Foreground=B(color),FontWeight=bold?FontWeights.SemiBold:FontWeights.Normal,
            VerticalAlignment=VerticalAlignment.Center, TextTrimming=TextTrimming.CharacterEllipsis };
    }
    Shape Glyph(int index,string color) {
        var shape=new Shape{Data=Geometry.Parse(icons[index]),Stroke=B(color),StrokeThickness=1.85,StrokeLineJoin=PenLineJoin.Round,
                StrokeEndLineCap=PenLineCap.Round,StrokeStartLineCap=PenLineCap.Round,Width=24,Height=24,VerticalAlignment=VerticalAlignment.Center};
        return shape;
    }
    void Menu(){
        Area("Nav").Children.Clear();Area("Links").Children.Clear();
        string[] names=pages.Concat(installed?new[]{"运行日志","打卡截图","环境自检"}:new[]{"运行日志","打卡截图"}).ToArray();
        for(int i=0;i<names.Length;i++){
            int n=i;bool active=i==page;
            string color=active?"#5042D3":"#58627B";
            var panel=new StackPanel{Orientation=Orientation.Horizontal,Width=107};
            var label=Label(names[i],i<3?15:14,color,active);label.Margin=new Thickness(12,0,0,0);
            panel.Children.Add(Glyph(i==5?2:i,color));panel.Children.Add(label);
            var b=new Button{Content=panel,Margin=new Thickness(0,0,0,7),Height=i<3?47:40,Background=B(active?"#EEECFF":"White"),BorderBrush=Brushes.Transparent};
            AutomationProperties.SetName(b,names[i]);
            b.Click+=delegate{
                if(n<3)Navigate(n);
                else try{
                    if(n==5){
                        Process.Start(new ProcessStartInfo(System.Reflection.Assembly.GetExecutingAssembly().Location,"--check"){WorkingDirectory=root});
                        return;
                    }
                    string dir=Path.Combine(root,n==3?"logs":"evidence");
                    if(!Directory.Exists(dir))throw new Exception("尚未生成"+names[n]+"。");
                    Process.Start(new ProcessStartInfo{FileName=dir,UseShellExecute=true});
                }catch(Exception ex){Error(ex);}
            };
            Area(i<3?"Nav":"Links").Children.Add(b);
        }
    }
    internal void Navigate(int index){
        if(index==page)return;
        if(page==2 && dirty && !Discard())return;
        if(index==2)try{LoadSettings();}catch(Exception e){Error(e);return;}
        if(page==2)dirty=false;
        page=index;
        string[] ids={"Overview","History","Editor"};
        for(int i=0;i<3;i++)Area(ids[i]).Visibility=page==i?Visibility.Visible:Visibility.Collapsed;
        Txt("PageName").Text=pages[index]; Menu();
        Btn("Test").Visibility=page==0?Visibility.Visible:Visibility.Collapsed;
        Btn("Refresh").Visibility=page==2?Visibility.Collapsed:Visibility.Visible;
        Txt("LastRead").Visibility=Btn("Refresh").Visibility;
        if(index==1){weekOffset=0;History();}
        if(index==0)Refresh();
    }
    void Init(){
        var grove=Get<Canvas>("Grove");
        foreach(int[] pt in new[]{new[]{477,128,32},new[]{489,124,48},new[]{503,126,24},new[]{529,133,40},new[]{550,135,25},new[]{824,122,30},new[]{839,119,46},new[]{856,112,56},new[]{869,114,37}}){
            var pine=new Shape{Data=Geometry.Parse("M0,0 L-8,21 -4,20 -12,33 -7,32 -16,49 -2,47 -2,56 2,56 2,47 16,49 7,32 12,33 4,20 8,21Z"),
                Fill=B(pt[0]>700?"#302F7B":"#302D7C"),RenderTransform=new ScaleTransform(pt[2]/56.0,pt[2]/56.0)};
            Canvas.SetLeft(pine,pt[0]);Canvas.SetTop(pine,pt[1]-pt[2]);grove.Children.Add(pine);
        }
        Menu();
        InstallWindowTest();
        var titles=Get<Grid>("Columns");Columns(titles);
        int i=0;
        foreach(string name in new[]{"打卡节点","计划时间","打卡状态","记录时间","说明"})Put(titles,i++,Label(name,13,Hint));
        Btn("Refresh").Click+=delegate{if(page==1)History();else Refresh();};
        Btn("WeekBack").Click+=delegate{weekOffset--;History();};
        Btn("WeekAhead").Click+=delegate{weekOffset++;History();};
        Btn("ThisWeek").Click+=delegate{weekOffset=0;History();};
        timer.Tick+=delegate{if(IsVisible && WindowState!=WindowState.Minimized && !busy){if(page==0)Refresh();else if(page==1)History();}};
        Loaded+=delegate{if(IsVisible){timer.Start();Refresh();}};
        Closed+=delegate{stopped=true;timer.Stop();};
    }
    static void Columns(Grid row){
        foreach(int width in new[]{166,128,141,143})row.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(width)});
        row.ColumnDefinitions.Add(new ColumnDefinition());
    }
    static void Put(Grid g,int index,FrameworkElement item){Grid.SetColumn(item,index);g.Children.Add(item);}
    Border Chip(string text,int level){
        return new Border{Background=B(tint[level]),CornerRadius=new CornerRadius(8),HorizontalAlignment=HorizontalAlignment.Left,
            VerticalAlignment=VerticalAlignment.Center,Padding=Pad(11,5),Child=Label(text,13,tone[level],true)};
    }
    void Row(SlotStatus slot,int i){
        var row=new Grid{Margin=Pad(24,0)};
        Columns(row);
        var node=new StackPanel{Orientation=Orientation.Horizontal,VerticalAlignment=VerticalAlignment.Center};
        var glyph=new Border{Width=34,Height=34,CornerRadius=new CornerRadius(11),Margin=new Thickness(0,0,11,0),
            Background=B(new[]{"#FFF2DF","#FFEEEA","#E8F3FF","#EEEBFF"}[i]),Child=Glyph(i+5,new[]{"#CA7312","#E46546","#307DD2","#6850CD"}[i])};
        node.Children.Add(glyph);node.Children.Add(Label(slot.Name,15,Dark,true));Put(row,0,node);
        var time=Label(slot.Time,17,Dark,true);time.FontFamily=new FontFamily("Segoe UI");Put(row,1,time);
        Put(row,2,Chip(slot.State,slot.Tone));
        var stamp=Label(slot.Stamp,16,slot.Stamp=="—"?Hint:Dark);stamp.FontFamily=new FontFamily("Segoe UI");Put(row,3,stamp);
        var detail=Label(slot.Detail,14,slot.Tone==3?tone[3]:Hint);detail.ToolTip=slot.Detail;Put(row,4,detail);
        Area("Records").Children.Add(new Border{Child=row,BorderBrush=B("#EEF0F6"),BorderThickness=new Thickness(0,1,0,0)});
    }
    void Device(string caption,string text,int level,string tip,int toggle=0,bool on=false) {
        var line=new Grid{Margin=new Thickness(0,0,24,0),ToolTip=tip};
        var stack=new StackPanel{VerticalAlignment=VerticalAlignment.Center};
        stack.Children.Add(Label(caption,13,Hint));
        var value=new StackPanel{Orientation=Orientation.Horizontal,Margin=new Thickness(0,4,0,0)};
        value.Children.Add(new System.Windows.Shapes.Ellipse{Fill=B(tone[level]),Width=8,Height=8,Margin=new Thickness(0,1,8,0)});
        value.Children.Add(Label(text,14,Dark,true));stack.Children.Add(value);line.Children.Add(stack);
        if(toggle>0){
            var track=new Grid{Width=37,Height=21};
            track.Children.Add(new Border{CornerRadius=new CornerRadius(11),Background=B(on?Blue:"#AFB5C8")});
            track.Children.Add(new System.Windows.Shapes.Ellipse{Width=15,Height=15,Fill=Brushes.White,Margin=Pad(3,0),HorizontalAlignment=on?HorizontalAlignment.Right:HorizontalAlignment.Left});
            var button=new Button{Content=track,BorderBrush=Brushes.Transparent,Padding=Pad(3,6),HorizontalAlignment=HorizontalAlignment.Right};
            AutomationProperties.SetName(button,(on?"关闭":"开启")+caption);
            button.Click+=delegate{Switch(toggle,!on);};
            line.Children.Add(button);
        }
        Area("Health").Children.Add(line);
    }
    async void Switch(int kind,bool on){
        if(busy || last==null)return;
        if(kind==1 && !on && MessageBox.Show(this,"暂停后将跳过后续自动打卡，直到你重新开启。确定暂停吗？","暂停自动打卡",MessageBoxButton.YesNo,MessageBoxImage.Question)!=MessageBoxResult.Yes)return;
        try{
            busy=true;Ui.IsEnabled=false;
            var config=new Settings(root);
            if(config.Original!=last.Config.Original)throw new Exception("配置已变化，请刷新后再试。");
            if(kind==1)config.Running=on;else config.Quiet=on;
            await Task.Run(()=>Store.Save(config,TaskEdit.Prepare));
        }catch(Exception e){Error(e);}
        finally{busy=false;Ui.IsEnabled=true;Refresh();}
    }
    void ReadLabel(DateTime date){
        Txt("DayLabel").Text=date.ToString("M 月 d 日   dddd",CultureInfo.GetCultureInfo("zh-CN"));
        Txt("LastRead").Text=date.ToString("HH:mm:ss")+" 已刷新";
    }
    internal void ShowSnapshot(Snapshot data){
        last=data;
        ReadLabel(data.Now);
        var cfg=data.Config;var slots=data.Slots;
        if(tray!=null)tray.Update(cfg);
        var key=string.Join("|",slots.Select(a=>a.Time+a.State+a.Stamp+a.Detail))+
                cfg.Original+data.Ding+data.Rest+data.TaskText+data.TaskDetail+data.Error;
        if(key==displayed)return;
        displayed=key;
        int count=slots.Count(x=>x.Tone==1);
        Txt("Done").Text=count.ToString();Txt("Denom").Text="/ "+slots.Count;
        Txt("HeroLabel").Text=data.Rest?"今日休息":"今日已确认";
        var warnings=slots.Where(x=>x.Tone==3 || x.Tone==2).ToList();
        var next=slots.FirstOrDefault(x=>x.Tone==4);
        string note=warnings.Any()?string.Join("   ·   ",warnings.Select(x=>x.Name+x.State)):
            data.Rest?"今天无需自动打卡":count==4?"今日四次打卡均已确认":!cfg.Running?"自动打卡已暂停":cfg.Dry?"当前为试运行模式":
            next!=null?"下一次    "+next.Time+"    "+next.Name:"请检查下方任务状态";
        Txt("HeroDesc").Text=data.Stale?data.Error:note;Txt("HeroDesc").ToolTip=note;
        var bars=Area("Bars");bars.Children.Clear();
        for(int i=0;i<4;i++)bars.Children.Add(new Border{Margin=new Thickness(0,0,5,0),CornerRadius=new CornerRadius(4),Background=B(i<count?"#A0F5D5":"#55FFFFFF")});
        Area("Records").Children.Clear();for(int i=0;i<slots.Count;i++)Row(slots[i],i);
        Area("Health").Children.Clear();
        Device("自动打卡",!cfg.Running?"已暂停":cfg.Dry?"试运行":"已开启",!cfg.Running?0:cfg.Dry?2:1,"切换后立即保存。暂停会跳过后续的自动打卡。",1,cfg.Running);
        Device("钉钉客户端",data.Ding?"进程运行中":"未运行",data.Ding?1:0,"仅检测客户端进程，登录状态请在钉钉查看。");
        Device("Windows 计划任务",data.TaskText,data.TaskTone,data.TaskDetail);
        Device("轻打扰模式",cfg.Quiet?"已开启":"已关闭",cfg.Quiet?1:0,"键鼠忙时先等待，减少自动切换窗口。持续占用可能导致本次未完成。",2,cfg.Quiet);
        Txt("Foot").Text=data.Stale?data.Error:"记录时间为本机确认或报错的时间。手机和手动打卡请以钉钉为准。";
    }
    async void Refresh(){
        if(busy||stopped)return;
        if(refreshing){refreshAgain=true;return;}
        refreshing=true;Btn("Refresh").IsEnabled=false;
        try{
            var prior=last;
            var current=await Task.Run(()=>Snapshot.Read(root,DateTime.Now,prior));
            if(!busy && !stopped && !refreshAgain && page==0)ShowSnapshot(current);
        }
        catch(Exception e){
            displayed=null; Txt("LastRead").Text="刷新失败";
            Txt("HeroDesc").Text="本地数据暂时不可用，请重新刷新";
            Txt("Foot").Text=e.Message;
        }finally{
            refreshing=false;Btn("Refresh").IsEnabled=true;
            if(refreshAgain){refreshAgain=false;if(page==0)Refresh();}
        }
    }
    void History(){
        var today=DateTime.Today;
        var start=today.AddDays(-((int)today.DayOfWeek+6)%7+7*weekOffset);
        Btn("WeekAhead").IsEnabled=weekOffset<0;
        Txt("HistoryDate").Text=start.ToString("yyyy.MM.dd")+"    –    "+start.AddDays(6).ToString("yyyy.MM.dd");
        try{
            var data=Snapshot.History(root);
            if(data==null)throw new InvalidDataException();
            var grid=Area("Ledger");grid.Children.Clear();
            foreach(string header in new[]{"日期","上午上班","上午下班","下午上班","下午下班"})grid.Children.Add(Cell(header,0,"",true));
            for(int n=0;n<7;n++){
                var day=start.AddDays(n);var key=Settings.Day(day);var rec=data.ContainsKey(key)?data[key]:null;
                grid.Children.Add(Cell(day.ToString("MM/dd")+"   周"+days[n],day==today?4:0,"",true));
                foreach(var p in s.Plans){
                    var item=rec!=null&&rec.ContainsKey(p.Id)?rec[p.Id]:null;
                    if(item==null){grid.Children.Add(Cell("—",0,""));continue;}
                    var result=item.Apply(new SlotStatus(),day);
                    string time=result.Tone==1 && result.Stamp.Length>=5?"  "+result.Stamp.Substring(0,5):"";
                    grid.Children.Add(Cell(result.State+time,result.Tone,item.at+"  "+item.note));
                }
            }
            Txt("HistoryHint").Text="显示本机确认时间。横线表示没有记录，鼠标悬停可查看详细时间和备注。";
            ReadLabel(DateTime.Now);
        }catch(Exception){Txt("HistoryHint").Text="本地记录暂时无法读取，请稍后刷新。"; Txt("LastRead").Text="刷新失败";Area("Ledger").Children.Clear();}
    }
    Border Cell(string value,int level,string tip,bool header=false){
        var label=Label(value,14,header&&level==0?Dark:tone[level],header);label.HorizontalAlignment=HorizontalAlignment.Center;
        var cell=new Border{Background=B(header?"#F7F8FC":level==0?"White":tint[level]),Child=label,Margin=Pad(4,4),CornerRadius=new CornerRadius(9)};
        if(tip!="")cell.ToolTip=tip;
        return cell;
    }
}
}

