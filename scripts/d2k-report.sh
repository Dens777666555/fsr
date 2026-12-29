#!/bin/sh
# Loaded only for d2k_issue_report. Never put raw log data in shell variables,
# temporary files, command arguments, or a response to the browser.
fsr_d2k_excerpt() (
  _host="$1"; shift
  _c="" _d=""
  for _dir do
    [ -d "$_dir" ] && [ ! -L "$_dir" ] && [ ! -L "${_dir%/*}" ] || continue
    for _log in d2kc.log d2kd.log; do
      _path="$_dir/$_log"
      [ -f "$_path" ] && [ -r "$_path" ] && [ ! -L "$_path" ] || continue
      case "$_log" in
        d2kc.log) _c="${_c:-$_path}" ;;
        d2kd.log) _d="${_d:-$_path}" ;;
      esac
    done
  done
  [ -n "$_c$_d" ] || exit 2
  {
    for _path in "$_c" "$_d"; do
      [ -n "$_path" ] || continue
      # A huge unterminated line must not make awk read an unbounded record.
      tail -c 65536 "$_path" 2>/dev/null | sed "s/^/${_path##*/} /"
      printf '\n'
    done
  } | fsr_d2k_filter log "$_host"
)

# POSIX awk, also used for the existing fallback table and device fields.
fsr_d2k_filter() {
  LC_ALL=C awk -F'\t' -v mode="$1" -v host="${2:-}" '
    BEGIN {
      hx="[0-9a-fA-F]"; pair=hx hx; quad=pair pair
      mac=pair "[:-]" pair "[:-]" pair "[:-]" pair "[:-]" pair "[:-]" pair
      dotted=quad "[.]" quad "[.]" quad
      limit=(host=="" ? 28 : 24)
    }
    function clip(s,n) {
      if(length(s)<=n) return s
      n-=3
      while(n && substr(s,n+1,1) ~ /[\200-\277]/) n--
      return substr(s,1,n) "..."
    }
    function opaque(word,   n,k,parts) {
      if(tolower(word) ~ /(^|[^a-z0-9])(gh[pousr]_|github_pat_|sk-|aiza|xox[baprs]-|eyj[a-z0-9_.-]+[.])|@/) return 1
      if(length(word)<24) return 0
      n=split(word,parts,/[^a-zA-Z0-9_+\/=-]+/)
      for(k=1;k<=n;k++) if(length(parts[k])>=24) return 1
      return 0
    }
    function clean(s,   low,n,i,word,out) {
      gsub(/[[:cntrl:]\140<>|]/," ",s)
      gsub(/[[:alpha:]][[:alnum:]+.-]*:\/\/[^[:space:]]+/,"[url]",s)
      low=tolower(s)
      # D2K measurement counters use "pass=0 fail=3" (not a credential).
      if(match(low,/ pass=[0-9]+ fail=[0-9]+/))
        low=substr(low,1,RSTART) "stat" substr(low,RSTART+5)
      # Discard the rest of the field, including quoted and multi-word values.
      if(match(low, /([[:alnum:]_-]*(token|secret|password|passwd|passphrase|cookie|bearer|authorization|credential|signature|license|key|session|pwd|psk|device[_-]?id)[[:alnum:]_-]*([^a-z0-9_.-]|$)|(^|[^a-z])(auth|sid|pass|jwt|токен|пароль|ключ)[ :=]|[?&][^ ]*=)/))
        s=substr(s,1,RSTART-1) "[redacted]"
      gsub(mac,"[mac]",s); gsub(dotted,"[mac]",s)
      gsub(/[0-9]+[.][0-9]+[.][0-9]+[.][0-9]+/,"[ip]",s)
      gsub(/[a-fA-F0-9:]*::[a-fA-F0-9:]*/,"[ip]",s)
      gsub(/[a-fA-F0-9]+:[a-fA-F0-9]+:[a-fA-F0-9]+:[a-fA-F0-9:]+/,"[ip]",s)
      n=split(s,word,/[[:space:]]+/)
      for(i=1;i<=n;i++) {
        if(!length(word[i])) continue
        if(opaque(word[i])) word[i]="[redacted]"
        out=out (out==""?"":" ") word[i]
      }
      return out
    }
    mode=="fields" {print clip(clean(substr($0,1,512)),100); next}
    mode=="rows" {
      dom=tolower($2)
      if(NF>=2 && length(dom)<=253 && dom ~ /^[a-z0-9.-]+[.][a-z][a-z0-9-]+$/ &&
         (host=="" || dom==host) && clean(dom)==dom)
        printf "\t%s\t%s\t%s\t%s\n",dom,clip(clean($3),48),clip(clean($4),220),clip(clean($5),180)
      next
    }
    # Find the next eligible row from this file, newest first. A search ID
    # may first appear on a measurement and only get its target at the end.
    function previous(src,    j) {
      while(left[src]>0 && count[src]-left[src]<96) {
        j=src SUBSEP ((--left[src])%96)
        if(host=="" && confirmed[ref[j]]) continue
        if(direct[j] || (ref[j]!="" && related[ref[j]] && !ambiguous[ref[j]])) return j
      }
      return ""
    }
    /^(d2kc|d2kd)[.]log / {
      if(length($0)>4096) next
      src=substr($0,4,1); line=substr($0,10); low=tolower(line)
      id=""
      if(match(low,/(^|[^a-z0-9_])search=[0-9]+/) ||
         (low ~ /замер |measure / && match(low,/(^| )id=[0-9]+/))) {
        id=substr(low,RSTART,RLENGTH); sub(/^.*=/,"",id)
        if(length(id)>20 || id=="0") id=""
      }
      if(host!="") {
        names=low; gsub(/[^a-z0-9_.-]+/," ",names)
        found=index(" " names " "," " host " ")>0
        if(match(low,/(^|[[:space:]])(target|domain|host|sni)=[a-z0-9_.-]+/)) {
          target=substr(low,RSTART,RLENGTH); sub(/^.*=/,"",target)
          if(target!=host) found=0
        }
        if(!found && (low ~ /(^|[[:space:]])(target|domain|host|sni)=/ ||
          names ~ /[a-z0-9-]+[.][a-z][a-z0-9-]+( |$)/)) {
          if(id!="") ambiguous[id]=1
          next
        }
      } else {
        if(low ~ /outcome=([a-z-]+-confirmed|confirmed|ok|success)|ПОДТВЕРЖДЕНО| НАЙДЕН /) {
          if(id!="") confirmed[id]=1
          next
        }
        found=low ~ /итог поиска|Итог поиска|план |План |dns pilot|не подтверд|не подобран|неубедител|не дошел|не дошёл|истек|истёк|timeout|timed out|outcome=(failed|inconclusive)|fail=[1-9]/
      }
      if(!found && id=="") next
      if(found && id!="") related[id]=1
      stamp=-1
      if(match(line,/[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/))
        stamp=substr(line,RSTART,2)*3600+substr(line,RSTART+3,2)*60+substr(line,RSTART+6,2)
      j=src SUBSEP (count[src]++%96)
      rows[j]=clip(clean(line),440); times[j]=stamp; ref[j]=id; direct[j]=found
    }
    END {
      if(mode!="log") exit
      left["c"]=count["c"]; left["d"]=count["d"]
      c=previous("c"); d=previous("d")
      while((c!="" || d!="") && total<limit) {
        # Merge the two clock-ordered tails, including a midnight rollover.
        delta=times[c]-times[d]
        newer=(times[c]<0 || times[d]<0 || delta==0 ? last!="c" : (delta>0 && delta<43200) || delta < -43200)
        if(d=="" || (c!="" && newer)) {j=c; last="c"; c=previous("c")}
        else {j=d; last="d"; d=previous("d")}
        if(rows[j]=="") continue
        output[++total]="[d2k" last ".log] " rows[j]
      }
      # Reserve room for every selected event. Give spare space to the latest
      # diagnostics first, keeping short excerpts (including why=) intact.
      budget=3584
      for(i=1;i<=total;i++) {
        output[i]=clip(output[i],budget-1-112*(total-i))
        budget-=length(output[i])+1
      }
      for(i=total;i>0;i--) print output[i]
    }'
}
