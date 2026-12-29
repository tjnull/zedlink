import React, {useState} from "react";
import {createRoot} from "react-dom/client";
import {flushSync} from "react-dom";

const paths = {
  home: "M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z",
  chat: "M4 4h16v13H9l-5 4zM8 9h8M8 13h5",
  folder: "M3 5h7l2 2h9v13H3zM3 10h18",
  terminal: "M4 6l6 6-6 6M12 18h8",
  changes: "M6 8v8M18 8v1a3 3 0 01-3 3H9a3 3 0 00-3 3M6 3a2.5 2.5 0 100 5 2.5 2.5 0 000-5M18 3a2.5 2.5 0 100 5 2.5 2.5 0 000-5M6 16a2.5 2.5 0 100 5 2.5 2.5 0 000-5",
  add: "M12 4v16M4 12h16",
  arrow: "M5 12h14m-6-6 6 6-6 6",
  activity: "M2 12h5l3-8 4 16 3-8h5",
  search: "M11 4a7 7 0 100 14 7 7 0 000-14M16 16l5 5",
  settings: "M4 7h6m4 0h6M4 17h10m4 0h2M10 4v6M17 14v6",
  bell: "M5 10a7 7 0 0114 0v4l2 3H3l2-3zM10 20q2 3 4 0",
  monitor: "M3 4h18v13H3zM12 17v4M8 21h8",
  star: "M12 3l3 6 6 .8-4.5 4.2 1 6-5.5-3-5.5 3 1-6L3 9.8 9 9z",
  next: "M9 6l6 6-6 6",
  check: "M4 12l5 5L20 6",
  unknown: "M5 12h14",
  warning: "M12 3L2 21h20L12 3zm0 6v5m0 3v.5",
  sun: "M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5M12 7a5 5 0 1 1 0 10 5 5 0 1 1 0-10",
  moon: "M20.8 14A9 9 0 0 1 10 3.2 9 9 0 1 0 20.8 14Z"
};
type Glyph = keyof typeof paths;
function Icon({name}: {name: Glyph}) {
  return <svg className="wh-icon" viewBox="0 0 24 24" aria-hidden="true"><path d={paths[name]}/></svg>;
}

type Row = {
  id:string; title:string; project:string; workspace:string; agent:string; image:string|null;
  label:string; current:boolean; running:boolean; attention:boolean; open:()=>void;
};
type Project = {id:string; name:string; online:boolean; favorite:boolean; selected:boolean; choose:()=>void};
type Action = "chat"|"settings"|"alerts"|"inbox"|"new"|"files"|"terminal"|"changes"|"connection";
type Props = {
  light:boolean; toggleTheme:()=>void;
  resources: string;
  catalog?: {id:string; name:string; kind:string; opened:number; open:()=>void}[];
  wake?: {name:string; send:()=>void};
  machines: {origin:string;status:string;focus:()=>void;remove:()=>void}[];
  addMachine:(origin:string)=>string;
  projects: Project[]; rows: Row[]; name:string; ready:boolean; readOnly:boolean;
  canCreate:boolean; canUseTools:boolean; terminal:boolean; files:boolean; changes:boolean;
  webPush:boolean; demo:boolean; action:(action:Action)=>void;
};

function Home(p:Props) {
  const [filter,setFilter]=useState<"Current"|"Running"|"Attention"|"Shared">("Current");
  const [machine,setMachine]=useState("");
  const [problem,setProblem]=useState("");
  const [query,setQuery]=useState("");
  const [project,setProject]=useState("");
  const clean=query.trim().toLowerCase();
  const selectedProject=p.projects.find(item=>item.id===project);
  const rows=p.rows.filter(row=>(!selectedProject || row.project===project)
    && [row.title,row.workspace,row.agent].some(value=>value.toLowerCase().includes(clean)));
  const pick={
    Current:rows.filter(row=>row.current || row.attention || row.running || !!clean),
    Running:rows.filter(row=>row.running),
    Attention:rows.filter(row=>row.attention),
    Shared:rows
  };
  const tools:[Action,Glyph,string,boolean][]=[
    ["terminal","terminal","Terminal",p.terminal],["files","folder","Project files",p.files],
    ["changes","changes","Code changes",p.changes]];
  const nav=(action:Action,icon:Glyph,label:string)=><button type="button" onClick={()=>p.action(action)}><Icon name={icon}/>{label}</button>;
  const switchLabel=p.light?"Switch to OLED black":"Switch to light theme";
  return <div className="wh-frame">
    <nav className="wh-nav" aria-label="Gateway navigation">
      <div className="wh-brand">
        <svg viewBox="0 0 32 32" width="28" height="28" aria-hidden="true">
          <path d="M3 5H29L7 27H29M2 16H9M23 16H30" fill="none" stroke="currentColor" strokeWidth="3.6"/>
        </svg>
        ZedLink{p.demo&&<small>Mock preview</small>}
      </div>
      <div className="wh-links">
        <button aria-current="page" onClick={()=>{setFilter("Current");setProject("");setQuery("");}}><Icon name="home"/>Home</button>
        <button id="home-chat" onClick={()=>p.action("chat")}><Icon name="chat"/>Chats</button>
        {nav("inbox","activity","Activity")}
        {nav("settings","settings","Settings")}
      </div>
      <div className="wh-status">
        <button className="wh-health" onClick={()=>p.action("connection")} data-online={p.ready}>
          <Icon name={p.ready?"check":"warning"}/>{p.ready?"Connected":"Check connection"}
        </button>
        <button id="home-theme" onClick={p.toggleTheme} aria-label={switchLabel} title={switchLabel}>
          <Icon name={p.light?"moon":"sun"}/>
        </button>
      </div>
    </nav>
    <div className="wh-body">
      <header className="wh-heading">
        <div className="wh-intro">
          <div className="wh-kicker"><Icon name="monitor"/>Desktop Zed{p.readOnly && " · View only"}</div>
          <h1>{p.name}</h1>
          <div className="wh-summary">{p.projects.length === 1 ? (p.projects[0].online ? "1 project online" : "Project offline") : p.projects.filter(v=>v.online).length + " of " + p.projects.length + " projects online"}
            <span>·</span>{p.rows.filter(v=>v.running).length} running</div>
        </div>
        <div className="wh-actions">
          <button className="wh-resume" onClick={()=>p.action("chat")}>{p.canUseTools?"Resume chat":"Browse chats"}<Icon name="arrow"/></button>
          {p.canCreate && <button className="wh-create" onClick={()=>p.action("new")}><Icon name="add"/>New session</button>}
        </div>
      </header>
      <div className="wh-columns">
        <div className="wh-primary">
          <div className="wh-title"><h2>Sessions</h2><label><Icon name="search"/><input type="search" placeholder="Find a session" aria-label="Find a session" value={query} onChange={event=>setQuery(event.target.value)}/></label></div>
          <div className="wh-tabs" role="group" aria-label="Session status">
            {(Object.keys(pick) as (keyof typeof pick)[]).map(name=><button key={name} aria-pressed={filter===name} onClick={()=>setFilter(name)}>{name}<b>{pick[name].length}</b></button>)}
          </div>
          {selectedProject&&<button className="wh-reset" onClick={()=>setProject("")}>{selectedProject.name} ×</button>}
          <div className={p.projects.length>1?"wh-sessions multiple-projects":"wh-sessions"}>
            {pick[filter].length>0 && <div className="wh-labels" aria-hidden="true">
              <span>Session</span><span>Agent</span><span>Status</span>
            </div>}
            {pick[filter].map(row=><button className="wh-row" key={JSON.stringify([row.project,row.id])} onClick={row.open}>
              <span className="wh-description"><strong>{row.title}</strong><small>{row.workspace}</small></span>
              <span className="wh-agent">{row.image?<img className="agent-artwork" src={row.image} alt=""/>:<Icon name="chat"/>}<span>{row.agent}</span></span>
              <span className="wh-phase" data-kind={row.attention?"attention":row.running?"running":row.label==="Ready"?"idle":"unknown"}>
                <Icon name={row.attention?"warning":row.running?"activity":row.label==="Ready"?"check":"unknown"}/>{row.label}
              </span>
              <Icon name="next"/>
            </button>)}
            {!pick[filter].length && <div className="wh-empty"><Icon name="chat"/><h3>{clean?"No matching sessions":filter==="Attention"?"Nothing needs attention":filter==="Running"?"No agents running":filter==="Current"?"No current sessions":"No shared sessions"}</h3>
              <p>{p.rows.length?"Check shared sessions or choose a different project.":"Share a conversation with /remote-control in desktop Zed."}</p>
              {!!p.rows.length&&<button onClick={()=>{setProject("");setQuery("");setFilter("Shared");}}>Show all shared sessions</button>}</div>}
          </div>
        </div>
        <aside className="wh-side">
          <section><h2>Projects</h2><div className="wh-card">
            {p.projects.map(item=><div key={item.id} className="wh-project" data-selected={item.selected}>
              <button aria-pressed={item.id===project} onClick={()=>setProject(project===item.id?"":item.id)}>
                <Icon name={item.favorite?"star":"folder"}/><span>{item.name}</span>
                <small>{item.online?(item.selected?"Active":"Online"):"Offline"}</small>
              </button>
              {!item.selected && item.online && <button aria-label={"Switch to "+item.name} title="Switch project" onClick={item.choose}><Icon name="arrow"/></button>}
            </div>)}
          </div></section>
          {p.canUseTools&&<section><h2>Workspace</h2><div className="wh-tools">
            {tools.map(([action,icon,label,enabled])=><button key={action} disabled={!enabled} onClick={()=>p.action(action)}><Icon name={icon}/>{label}<Icon name="next"/></button>)}
          </div></section>}
          {!!p.catalog?.length && <section>
            <h2>Open on desktop</h2>
            <div className="wh-tools">
              {p.catalog.map(item=><button key={item.id} onClick={item.open}>
                <Icon name="monitor"/><span>{item.name}<small style={{display:"block"}}>
                  {new Map([["ssh","SSH"],["container","Dev Container"],["local","Local"],
                    ["ssh-wsl","WSL · SSH"],["ssh-vm","Virtual machine · SSH"],["ssh-container","Container · SSH"]]).get(item.kind) ?? "Desktop"}
                  {item.opened > 0 ? " · Requested " + new Date(item.opened*1000).toLocaleDateString() : ""}
                </small></span><Icon name="next"/>
              </button>)}
            </div>
          </section>}
          <section className="wh-machines">
            <h2>Machines</h2>
            {p.resources && <p className="wh-resources">{p.resources}</p>}
            {p.wake && <button className="quiet" id="wake-machine" onClick={p.wake.send}>Wake {p.wake.name}</button>}
            {p.machines.map(host=><div className="wh-machine" key={host.origin}>
              <button onClick={host.focus}><strong>{host.origin}</strong><small>{host.status}</small></button>
              <button onClick={host.remove} aria-label={"Disconnect "+host.origin}>×</button>
            </div>)}
            <details>
              <summary><Icon name="add"/> Monitor another machine</summary>
              <p>Pair in the new tab and confirm sharing activity counts. Keep both tabs open.</p>
              <form onSubmit={event=>{
                event.preventDefault();
                const error=p.addMachine(machine.trim());
                setProblem(error);
                if(!error) setMachine("");
              }}>
                <input type="url" required autoComplete="off" aria-label="Gateway HTTPS address" placeholder="https://computer.example" value={machine}
                  onChange={event=>setMachine(event.target.value)}/>
                <button>Open</button>
              </form>
              {problem&&<p role="alert">{problem}</p>}
            </details>
          </section>
          <button className="wh-alerts" onClick={()=>p.action("alerts")}><Icon name="bell"/><span>Web alerts<small>{p.webPush?"Enabled on this device":"Set up background alerts"}</small></span><Icon name="next"/></button>
        </aside>
      </div>
    </div>
  </div>;
}

declare global {
  interface Window { ZedLinkHome: { render: (props:Props|null)=>void } }
}
const mount = document.getElementById("workspace-home");
if (mount) {
  const root = createRoot(mount);
  window.ZedLinkHome = {render(props){flushSync(()=>root.render(props?<Home {...props}/>:null));}};
}
