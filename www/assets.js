// Offline SVG library. Only constant artwork is mounted here. Router data is rendered separately.
(() => {
  "use strict";
  const library = document.getElementById("panelArtwork");
  if (!library) return;
  library.innerHTML = `
    <symbol id="ic-modules" viewBox="0 0 24 24"><rect x="3" y="3" width="7" height="7" rx="1.6"/><rect x="14" y="3" width="7" height="7" rx="1.6"/><rect x="3" y="14" width="7" height="7" rx="1.6"/><rect x="14" y="14" width="7" height="7" rx="1.6"/></symbol>
    <symbol id="ic-plane" viewBox="0 0 24 24"><path d="M3 10.5 21 3l-6 18-4-7.8L3 10.5Zm8 2.7L21 3"/></symbol>
    <symbol id="ic-shield" viewBox="0 0 24 24"><path d="M12 2 4 5.5V11c0 5 3.6 8.4 8 11 4.4-2.6 8-6 8-11V5.5ZM8.5 12l2.4 2.5 4.7-5"/></symbol>
    <symbol id="ic-server" viewBox="0 0 24 24"><rect x="3" y="3.5" width="18" height="6.3" rx="2"/><rect x="3" y="14.2" width="18" height="6.3" rx="2"/><path d="M6.5 6.6h.5m-.5 10.8H7M11 6.6h5m-5 10.8h5"/></symbol>
    <symbol id="ic-arrow" viewBox="0 0 24 24"><path d="M5 12h14m-5-5 5 5-5 5"/></symbol>
    <symbol id="ic-northeast" viewBox="0 0 24 24"><path d="M6 18 18 6M7 6h11v11"/></symbol>
    <symbol id="ic-down" viewBox="0 0 24 24"><path d="m6 9 6 6 6-6"/></symbol>
    <symbol id="ic-chip" viewBox="0 0 24 24"><rect x="5" y="5" width="14" height="14" rx="3"/><path d="M9 2v3m6-3v3m0 14v3m-6-3v3M5 9H2m3 6H2m20-6h-3m3 6h-3M9 9h6v6H9z"/></symbol>
    <symbol id="ic-summary" viewBox="0 0 24 24"><path d="M4 18h16M5 14l4-5 4 3 6-7"/></symbol>
    <symbol id="ic-layers" viewBox="0 0 24 24"><path d="M12 2 2 7l10 5 10-5-10-5Zm-10 10 10 5 10-5M2 17l10 5 10-5"/></symbol>
    <symbol id="ic-groups" viewBox="0 0 24 24"><circle cx="6" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="12" r="3"/><path d="M6 9v6M9 6h2a3 3 0 0 1 3 3v0a3 3 0 0 0 1.4 2.5"/></symbol>
    <symbol id="ic-pulse" viewBox="0 0 24 24"><path d="M2 12h5l3-8 4 16 3-8h5"/></symbol>
    <symbol id="ic-globe" viewBox="0 0 24 24"><circle cx="12" cy="12" r="9.3"/><ellipse cx="12" cy="12" rx="4.1" ry="9.3"/><path d="M3 12h18"/></symbol>
    <symbol id="ic-backup" viewBox="0 0 24 24"><ellipse cx="12" cy="5.5" rx="8.5" ry="3.2"/><path d="M3.5 5.5v13c0 1.8 3.8 3.2 8.5 3.2.7 0 1.4 0 2-.1M20.5 5.5v6M3.5 12c0 1.8 3.8 3.2 8.5 3.2M18.5 14v7m-3-3 3 3 3-3"/></symbol>
    <symbol id="ic-undo" viewBox="0 0 24 24"><path d="M3 5v6h6M3.4 10.8a8.7 8.7 0 1 1 2 7m6.6-10v4.6l3 1.8"/></symbol>
    <symbol id="ic-report" viewBox="0 0 24 24"><path d="M6 2.5H14l5 5v13a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-17a1 1 0 0 1 1-1ZM14 3v5h5M8.5 12.5h7m-7 4H13"/></symbol>
    <symbol id="ic-sync" viewBox="0 0 24 24"><path d="M21 5v5h-5M3 19v-5h5M20.6 10A8.8 8.8 0 0 0 5 6.8M3.4 14a8.8 8.8 0 0 0 15.6 3.2"/></symbol>
    <symbol id="ic-search" viewBox="0 0 24 24"><circle cx="10.5" cy="10.5" r="7.1"/><path d="m16 16 5 5"/></symbol>
    <symbol id="ic-radar" viewBox="0 0 24 24"><circle cx="12" cy="12" r="2.4"/><path d="M8 5.4a7.6 7.6 0 0 0 0 13.2M16 5.4a7.6 7.6 0 0 1 0 13.2M5 3a11.4 11.4 0 0 0 0 18M19 3a11.4 11.4 0 0 1 0 18"/></symbol>
    <symbol id="ic-target" viewBox="0 0 24 24"><circle cx="12" cy="12" r="8.4"/><circle cx="12" cy="12" r="2.5"/><path d="M12 1v5m0 12v5M1 12h5m12 0h5"/></symbol>
    <symbol id="ic-bars" viewBox="0 0 24 24"><path d="M3 10v4m4.5-8v12M12 2v20m4.5-14v8M21 6v12"/></symbol>
    <symbol id="ic-plus" viewBox="0 0 24 24"><path d="M12 5v14m-7-7h14"/></symbol>
    <symbol id="ic-tick" viewBox="0 0 24 24"><path d="m5 12 5 5 9-10"/></symbol>
    <symbol id="ic-issue" viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M12 7v6m0 3v.5"/></symbol>
    <symbol id="ic-box" viewBox="0 0 24 24"><path d="M12 2 3 7v10l9 5 9-5V7L12 2ZM3 7l9 5 9-5M12 12v10M7.5 4.5l9 5"/></symbol>
    <symbol id="ic-scan" viewBox="0 0 24 24"><path d="M8 3H5a2 2 0 0 0-2 2v3m13-5h3a2 2 0 0 1 2 2v3M3 16v3a2 2 0 0 0 2 2h3m13-5v3a2 2 0 0 1-2 2h-3M6 12h3l2-4 2 8 2-4h3"/></symbol>
    <symbol id="ic-power" viewBox="0 0 24 24"><path d="M12 2v10M6.8 5.3a8.6 8.6 0 1 0 10.4 0"/></symbol>
    <symbol id="ic-restart" viewBox="0 0 24 24"><path d="M3.5 3.5V10H10m-6.4 0A8.7 8.7 0 1 1 5 17"/></symbol>
    <symbol id="ic-clear" viewBox="0 0 24 24"><path d="M4 19 3 17a2 2 0 0 1 .4-2.2l11-11a2 2 0 0 1 2.8 0l3 3a2 2 0 0 1 0 2.8L9 21H6Zm3-7 7 7m-5 2h12"/></symbol>
    <symbol id="ic-update" viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M12 7v10m-4-4 4 4 4-4"/></symbol>
    <symbol id="ic-logs" viewBox="0 0 24 24"><path d="M5 6h14M5 12h14M5 18h9"/></symbol>
    <symbol id="ic-settings" viewBox="0 0 24 24"><path d="M3 5h4m4 0h10M3 12h10m4 0h4M3 19h4m4 0h10"/><circle cx="9" cy="5" r="2"/><circle cx="15" cy="12" r="2"/><circle cx="9" cy="19" r="2"/></symbol>

    <!-- Refraction near the rim leaves the centre quiet for the live reading. -->
    <radialGradient id="sphere-depth" cx=".5" cy=".48" r=".535">
      <stop stop-color="var(--lens)" stop-opacity=".84"/>
      <stop offset=".57" stop-color="var(--lens)" stop-opacity=".94"/>
      <stop offset=".79" stop-color="var(--prism)" stop-opacity=".85"/>
      <stop offset=".91" stop-color="var(--lens)" stop-opacity=".82"/>
      <stop offset=".972" stop-color="var(--rim)" stop-opacity=".86"/>
      <stop offset="1" stop-color="var(--lens)"/>
    </radialGradient>
    <linearGradient id="sphere-lip" x1=".19" y1="0" x2=".75" y2="1">
      <stop stop-color="#fbffff"/><stop offset=".26" stop-color="#9dbbd0"/>
      <stop offset=".55" stop-color="#4a6377"/><stop offset=".8" stop-color="#a0baca"/>
      <stop offset="1" stop-color="#eaffff"/>
    </linearGradient>
    <linearGradient id="sphere-reflection" x1=".32" y1=".04" x2=".55" y2=".95">
      <stop stop-color="#fff" stop-opacity=".78"/><stop offset=".33" stop-color="#d4ebff" stop-opacity=".3"/>
      <stop offset="1" stop-color="#b3daff" stop-opacity="0"/>
    </linearGradient>
    <radialGradient id="caustic">
      <stop stop-color="#ecfcff" stop-opacity=".85"/><stop offset=".46" stop-color="#a8e1ff" stop-opacity=".44"/>
      <stop offset="1" stop-color="#98ddff" stop-opacity="0"/>
    </radialGradient>
    <clipPath id="globe-clip"><circle cx="82" cy="82" r="76"/></clipPath>
    <clipPath id="snow-border">
      <path clip-rule="evenodd" d="M0 0H164V164H0Z M32 57H132Q153 57 153 80T132 121H32Q11 121 11 80T32 57Z"/>
    </clipPath>
    <symbol id="flow-orb" viewBox="0 0 164 164">
      <circle cx="82" cy="82" r="80" fill="url(#sphere-depth)" stroke="url(#sphere-lip)" stroke-width="1.4"/>
      <circle cx="82" cy="82" r="76" fill="none" stroke="url(#sphere-lip)" opacity=".58"/>
      <path d="M12 71A72 72 0 0 1 142 42C111 14 42 14 12 71Z" fill="url(#sphere-reflection)"/>
      <ellipse cx="95" cy="139" rx="52" ry="16" transform="rotate(-14 95 139)" fill="url(#caustic)"/>
      <ellipse cx="22" cy="106" rx="7" ry="31" transform="rotate(-24 22 106)" fill="url(#caustic)" opacity=".62"/>
    </symbol>
    <symbol id="optical-core" viewBox="0 0 164 164">
      <circle cx="82" cy="82" r="55" fill="var(--lens)" fill-opacity=".46" stroke="url(#sphere-lip)" stroke-opacity=".18"/>
      <path d="M32 61A54 54 0 0 1 134 66Q92 29 32 61Z" fill="url(#sphere-reflection)" opacity=".5"/>
      <path d="M24 107C47 145 123 132 144 98C138 119 119 138 93 141C66 144 40 133 24 107Z"
        fill="url(#sphere-reflection)" opacity=".56"/>
      <path d="M41 118Q83 157 135 108M32 57Q51 20 98 29" fill="none" stroke="url(#sphere-lip)" opacity=".4"/>
    </symbol>
    <symbol id="sphere-highlights" viewBox="0 0 164 164" fill="none" stroke-linecap="round">
      <path d="M10 62A75 75 0 0 1 103 10Q45 5 10 62Z" fill="#fff" opacity=".6"/>
      <path d="M17 50A72 72 0 0 1 53 16" stroke="white" stroke-width="2.4" opacity=".96"/>
      <path d="M23 51Q32 30 62 19Q44 25 33 45Z" fill="url(#sphere-reflection)"/>
      <path d="M124 22Q143 35 150 57M9 85Q10 99 16 110" stroke="#f5fbff" stroke-width="1.8" opacity=".66"/>
      <path d="M49 151Q109 178 148 117" stroke="#ebffff" stroke-width="1.6" opacity=".79"/>
      <path d="M112 146Q141 131 149 104" stroke="#f0ffff" stroke-width="2.4" opacity=".7"/>
      <path d="M7 91Q14 146 82 157Q26 149 7 91Z" fill="#a7d8f6" opacity=".69"/>
    </symbol>

    <!-- A single evergreen, two banks of snow and a repeating flake tile. -->
    <symbol id="globe-tree" viewBox="0 0 164 164">
      <path d="M11 134Q42 118 82 129T153 121V164H11Z" fill="#b2cee3" opacity=".85"/>
      <path d="M7 122Q38 140 87 133T157 125V164H7Z" fill="#eaf7ff"/>
      <path d="M18 136Q57 123 103 138Q123 144 149 131V164H18Z" fill="#b5d4e8"/>
      <path d="M43 142Q98 135 130 149L96 159H51Z" fill="#f6fcff" opacity=".64"/>
      <g transform="translate(6.56 1) scale(.92)">
        <path d="M80 51h4v8h-4z" fill="var(--pine)"/>
        <path d="M82 19 71 34l5-1-9 11 7-1-12 12q20-4 40 0L90 43l7 1-9-11 5 1Z" fill="var(--pine)"/>
        <path d="M82 19 71 34l5-1-9 11 7-1-12 12 20-9Z" fill="#7dd3ba" opacity=".52"/>
        <path d="m74 32 8-5 7 4m-19 11 9-4 6 2m-18 12 9-4 7 1" stroke="#e0fff9" stroke-width="1.6" fill="none" opacity=".88"/>
        <path d="m82 10 1.6 4.4 4.6.2-3.6 2.9 1.2 4.2-3.8-2.3-3.8 2.3 1.2-4.2-3.6-2.9 4.6-.2Z" fill="#ffc65c"/>
      </g>
    </symbol>
    <g id="snow-crystals" fill="currentColor">
      <circle cx="53" cy="6" r="1.5"/><circle cx="22" cy="18" r="1.2"/><circle cx="101" cy="23" r="1"/>
      <circle cx="136" cy="13" r="1.55"/><circle cx="38" cy="44" r="1.7"/><circle cx="74" cy="38" r="1"/>
      <circle cx="119" cy="48" r="1.35"/><circle cx="148" cy="60" r="1"/><circle cx="21" cy="70" r="1.45"/>
      <circle cx="56" cy="78" r=".9"/><circle cx="95" cy="64" r="1.45"/><circle cx="132" cy="86" r="1.4"/>
      <circle cx="35" cy="100" r="1.2"/><circle cx="74" cy="109" r="1.6"/><circle cx="111" cy="102" r="1"/>
      <circle cx="14" cy="116" r="1.3"/><circle cx="54" cy="129" r="1.3"/><circle cx="145" cy="132" r="1.6"/>
      <circle cx="89" cy="145" r="1.1"/><circle cx="123" cy="153" r="1.2"/><circle cx="24" cy="151" r="1"/>
    </g>

    <!-- Clipped corners and a double bevel keep the facets legible at 54px. -->
    <linearGradient id="facet-top" x1=".25" y1="0" x2=".65" y2="1">
      <stop stop-color="#f7fbff"/><stop offset=".48" stop-color="#c5d2e0"/><stop offset="1" stop-color="#8d9fb2"/>
    </linearGradient>
    <linearGradient id="facet-edge" x1="0" y1=".5" x2="1" y2=".5">
      <stop stop-color="#bfcad7"/><stop offset=".23" stop-color="#76889e"/>
      <stop offset=".5" stop-color="#e1e9f0"/><stop offset=".51" stop-color="#7589a1"/>
      <stop offset=".84" stop-color="#475c77"/><stop offset="1" stop-color="#a8b8cd"/>
    </linearGradient>
    <linearGradient id="core" x1="0" y1="0" x2=".8" y2="1">
      <stop stop-color="#35465b"/><stop offset=".52" stop-color="#52657d"/><stop offset="1" stop-color="#24354b"/>
    </linearGradient>
    <symbol id="family-stone" viewBox="0 0 64 60">
      <path d="M3 22 32 6l29 16-2 13-18 17-9 4-9-4L5 35Z" fill="url(#facet-edge)" stroke="#7c8ca4" stroke-width=".7"/>
      <path d="m5 30 18 13v9L5 35zm54 0-18 13v9l18-17Z" fill="#f2f7ff" opacity=".45"/>
      <path d="m5 34 18 14 9 4 9-4 18-14M23 42v9m18-9v9m-9-5v9" stroke="currentColor" stroke-width="1.6" fill="none"/>
      <path d="M3 22 23 6l9-3 9 3 20 16-3 8-17 13-9 4-9-4L6 30Z" fill="url(#facet-top)" stroke="#92a5bb" stroke-width=".75"/>
      <path d="m3 22 20-16 3 6-13 10-7 8Zm20 21 3-7h12l3 7-9 4Zm35-13 3-8-10 1-13 13 3 7Z" fill="#fff" opacity=".68"/>
      <path d="m3 22 10 1 13 13-3 7L6 30Zm38-16-3 6 13 11 10-1Z" fill="#7187a1" opacity=".48"/>
      <path d="M13 23 26 12h12l13 11-13 13H26Z" fill="url(#core)" stroke="#e6edf7" stroke-width="1.2"/>
      <path d="M3 22 23 6l9-3 9 3 20 16M6 30l17 13 9 4 9-4 17-13M23 6l3 6m12 0 3-6M13 23H4m47 0h9M26 36l-3 7m15-7 3 7" fill="none" stroke="white" stroke-opacity=".72" stroke-width=".85"/>
      <path d="M17 23 28 14h8l11 9" stroke="#101e30" stroke-opacity=".54" fill="none"/>
    </symbol>

    <!-- Isometric folded frame with a translucent core and a separate status edge. -->
    <symbol id="tspu-cell" viewBox="0 0 64 66" stroke-linejoin="round">
      <path d="M32 3 59 17v31L32 63 5 48V17Z" fill="currentColor" fill-opacity=".08" stroke="#889bb0" stroke-width="1.15"/>
      <path d="M5 48 32 33l27 15M32 3v30" stroke="#8b9eb2" stroke-dasharray="2 2" fill="none"/>
      <path d="m5 48 27-15 27 15-27 15Z" fill="#637b92" fill-opacity=".36"/>
      <path d="M5 17 32 3l27 14-27 15Z" fill="url(#facet-top)" opacity=".93"/>
      <path d="m11 17 21-11 21 11-21 11Z" fill="#293b52" fill-opacity=".67" stroke="#e3eaf4" stroke-width=".95"/>
      <path d="m15 19 17-9 17 9-17 9Z" fill="currentColor" fill-opacity=".45"/>
      <path d="m23 17 9-4.6 9 4.6-9 5Z" fill="currentColor" stroke="#edf4ff" stroke-width=".75"/>
      <path d="M5 17 32 32v31L5 48Z" fill="#94a7be" fill-opacity=".48"/>
      <path d="M59 17 32 32v31l27-15Z" fill="#48617e" fill-opacity=".35"/>
      <path d="m10 25 18 10v20L10 45Zm44 0L36 35v20l18-10Z" fill="#425872" fill-opacity=".25" stroke="#d5e7fa" stroke-opacity=".8" stroke-width=".75"/>
      <path d="M5 17 32 32l27-15M32 32v31" fill="none" stroke="#edf5ff" stroke-width="1.35"/>
      <path d="m8 21 21 12m27-12L35 33M8 46l21 12m6 0 21-12" stroke="#627891" stroke-width="1.2"/>
      <path d="M7 29v18l16 9m34-27v18l-16 9" stroke="currentColor" stroke-width="2.4" fill="none"/>
      <path d="m24 37 8-4 8 4v11l-8 4-8-4Z" fill="#364a63" fill-opacity=".84"/>
      <path d="M5 23v-6l6-3m42 0 6 3v6M26 60l6 3 6-3" fill="none" stroke="#e9f1fa" stroke-width="1.4"/>
    </symbol>

    <symbol id="quiet-winter" viewBox="0 0 132 82" stroke-linecap="round" stroke-linejoin="round">
      <g fill="none" stroke="currentColor" stroke-width="1.6">
        <path d="M5 70h12c3-4 16-6 23-4-1-9 4-15 10-19m20-1c10 0 19 7 19 16 5-1 14 1 16 5h13m6 0h3M28 72c5 4 21 3 27 2s21-2 28 0c6 1 16 0 19-2"/>
        <path d="M44 52 25 43m7 3-3-8m2 8-8 3m59 2 14-15m-6 7 10-2m-6-3-1-6"/>
        <circle cx="57" cy="34" r="14.5"/>
        <path d="M42 41c5 6 19 12 28 5l1 4c-7 8-26 2-30-4zm23 12 5 11 6-3-6-10M36 27l28-12m-21 9-3-10 13-6 6 9m-17 2 14-6M62 34l13 1-11 4"/>
        <path d="M98 17v9m-4.5-4.5h9M19 27v5m-2.5-2.5h5m95 16v5m-2.5-2.5h5"/>
      </g>
      <path d="M52 35h.1m6-3h.1M55 58h.1M72 68h.1M96 65h.1" stroke="currentColor" stroke-width="3.2" stroke-linecap="round"/>
    </symbol>
    <symbol id="quiet-scan" viewBox="0 0 100 80" stroke="currentColor" fill="none">
      <circle cx="50" cy="40" r="32" opacity=".38" stroke-dasharray="2 5"/>
      <circle cx="50" cy="40" r="22" opacity=".65"/>
      <path d="m41 40 6 6 12-13" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"/>
      <path d="M9 40h12m58 0h12M50 0v11m0 58v11" opacity=".8"/>
    </symbol>
  `;
})();
