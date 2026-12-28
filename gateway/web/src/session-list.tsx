import "./workspace-home";
import React from "react";
import { createRoot } from "react-dom/client";
import { flushSync } from "react-dom";
import artwork from "../icons/agents/sources.json";

type Session = {
  id: string;
  title: string;
  agent: string;
  agentImage: string | null;
  status: string;
  running: boolean;
  attention: boolean;
  active: boolean;
  pinned: boolean;
  updated: boolean;
  tag: string;
  seenAt: number;
};

type SessionGroup = { label: string; sessions: Session[] };
type SessionListProps = {
  groups: SessionGroup[];
  emptyMessage: string;
  canClear: boolean;
  onSelect: (id: string) => void;
  onPin: (id: string) => void;
  onClear: () => void;
};

type SessionRowProps = Pick<SessionListProps, "onSelect" | "onPin"> & { session: Session };
const SessionRow = React.memo(function SessionRow({ session, onSelect, onPin }: SessionRowProps) {
  return <div className="session-row">
      <button type="button" data-thread-id={session.id}
        className={`thread-item ${session.active ? "active" : ""} ${session.running ? "running" : ""} ${session.attention ? "error" : ""}`}
        aria-current={session.active ? "page" : undefined}
        aria-label={`${session.title}, ${session.agent}, ${session.status}${session.updated ? ", new activity" : ""}`}
        onClick={() => onSelect(session.id)}>
        <span className="thread-badge">{session.agent}</span>
        <span className={`thread-status ${session.running ? "busy" : ""} ${session.attention ? "error" : ""}`}>
          {session.running && <span className="thread-progress" aria-hidden="true"><i/><i/><i/></span>}
          <span>{session.status}</span>
        </span>
        {session.agentImage && <img className="agent-artwork session-agent-artwork"
          src={session.agentImage} alt="" loading="lazy" decoding="async"/>}
        <strong>{session.title}</strong>
        {session.tag && <small className="session-tag">{session.tag}</small>}
        {session.updated && <small>New activity</small>}
      </button>
      <button type="button" className="session-pin" aria-label={`${session.pinned ? "Unpin" : "Pin"} ${session.title}`}
        aria-pressed={session.pinned} title={session.pinned ? "Unpin session" : "Pin session"} onClick={() => onPin(session.id)}>
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M8 3h8l-1.2 6 3.2 3v2H6v-2l3.2-3L8 3Z"/><path d="M12 14v7"/></svg>
      </button>
    </div>;
}, (previous, next) => previous.onSelect === next.onSelect && previous.onPin === next.onPin
  && (Object.keys(next.session) as (keyof Session)[]).every(key => previous.session[key] === next.session[key]));

function SessionList({ groups, emptyMessage, canClear, onSelect, onPin, onClear }: SessionListProps) {
  if (!groups.length) return <div className="sessions-empty"><p>{emptyMessage}</p>{canClear &&
    <button type="button" onClick={onClear}>Clear search and filters</button>}</div>;
  return <>{groups.map((group) => <React.Fragment key={group.label}>
    <h3 className="session-group">{group.label}</h3>
    {group.sessions.map(session => <SessionRow key={session.id} session={session} onSelect={onSelect} onPin={onPin}/>)}
  </React.Fragment>)}</>;
}

const container = document.getElementById("thread-list");
if (!container) throw new Error("Session list mount is missing");
const root = createRoot(container);

declare global {
  interface Window {
    ZedLinkSessions: { render: (props: SessionListProps) => void; agentImage: (id: string) => string | null };
  }
}

window.ZedLinkSessions = {
  agentImage(id) {
    return Object.hasOwn(artwork, id) ? `/icons/agents/${id}.svg` : null;
  },
  render(props) {
    // Session updates arrive from the existing native-thread controller. Commit before
    // it restores sidebar scroll position or reads a newly selected row.
    flushSync(() => root.render(<SessionList {...props}/>));
  },
};
