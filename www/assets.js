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

    <!-- A tilted meridian grid wraps the machined outlet on the near hemisphere. -->
    <radialGradient id="sphere-shell" cx=".28" cy=".18" r=".84">
      <stop stop-color="#edf4fb"/><stop offset=".29" stop-color="#aec1d5"/>
      <stop offset=".58" stop-color="#778ea9"/><stop offset=".87" stop-color="#394b62"/>
      <stop offset="1" stop-color="#1f2d41"/>
    </radialGradient>
    <linearGradient id="sphere-lip" x1="0" y1="0" x2=".85" y2="1">
      <stop stop-color="#f4faff"/><stop offset=".42" stop-color="#aec2d9"/>
      <stop offset=".65" stop-color="#5b708a"/><stop offset="1" stop-color="#c6d9ed"/>
    </linearGradient>
    <symbol id="flow-orb" viewBox="0 0 64 64">
      <circle cx="32" cy="32" r="29" fill="url(#sphere-shell)" stroke="url(#sphere-lip)" stroke-width="1.2"/>
      <g transform="rotate(-23 32 32)" fill="none" stroke="#182f49" stroke-width=".85" opacity=".68">
        <ellipse cx="32" cy="32" rx="11" ry="28.8"/>
        <ellipse cx="32" cy="32" rx="24" ry="28.8"/>
        <path d="M32 3v58M5 21c2 11 50 11 54 0M5 42c4 13 50 13 54 0M13 10c5 7 32 7 38 0"/>
        <path d="M3 32c4 12 54 12 58 0" stroke-width="1.7"/>
        <path d="M4 31c4 12 52 12 56 0M6 43c5 13 48 13 52 0M6 22c4 11 48 11 52 0" stroke="#e8f2ff"/>
      </g>
      <path d="M6.5 29A26 26 0 0 1 36 6.7" stroke="#f6fbff" stroke-width="1.7" stroke-linecap="round" fill="none"/>
      <path d="M19 55A27 27 0 0 0 55 46" stroke="#b7d1ed" stroke-width="1.1" fill="none" opacity=".8"/>
      <ellipse cx="47" cy="32" rx="10.5" ry="15" fill="#354358" stroke="url(#sphere-lip)" stroke-width="2"/>
      <ellipse cx="48" cy="32" rx="7.5" ry="12" fill="#101a27" stroke="#8098b4" stroke-width="1.2"/>
      <path d="M46 23c-4 4-4 14 0 18" fill="none" stroke="#c4d9ef" stroke-width="1.2"/>
    </symbol>

    <!-- Curves leave the same aperture. The lead strands carry brief highlights. -->
    <path id="exchange-run" pathLength="100" d="M1 43C46 42 56 12 111 16S199 25 243 15"/>
    <path id="exchange-arc" pathLength="100" d="M1 44C52 45 70 31 117 23S212 1 243 15"/>
    <g id="exchange-bundle">
      <path d="M1 43C46 42 56 12 111 16S199 25 243 15C212 1 164 15 117 23S52 45 1 44Z" fill="currentColor" fill-opacity=".12" stroke="none"/>
      <use href="#exchange-run" stroke-width="1.65"/>
      <use href="#exchange-arc" stroke-width="1.1"/>
      <path d="M1 42C40 39 67 25 106 24S193 3 243 15M1 44C38 44 70 7 109 12S209 30 243 15" opacity=".55"/>
      <path d="M1 44C57 41 62 32 112 19S204 7 243 15" opacity=".35"/>
    </g>
    <g id="delay-bundle">
      <path d="M1 45C57 45 71 34 121 43S213 52 243 45" stroke-width="1.45"/>
      <path d="M1 46C56 47 103 41 141 45S222 37 243 45C216 58 194 48 144 42S87 51 1 45Z" fill="currentColor" fill-opacity=".1" stroke="none"/>
      <path d="M1 46C56 47 103 41 141 45S222 37 243 45" opacity=".66"/>
      <path d="M1 45C87 51 94 36 144 42S216 58 243 45" opacity=".38"/>
    </g>
    <g id="target-bundle">
      <path d="M1 48C61 48 83 82 143 79S212 63 243 75C208 61 200 72 154 68S57 45 1 46Z" fill="currentColor" fill-opacity=".13" stroke="none"/>
      <path d="M1 47C68 48 82 81 146 74S209 64 243 75" stroke-width="1.45"/>
      <path d="M1 48C61 48 107 57 153 68S215 87 243 75M1 46C57 45 108 64 154 68S208 61 243 75" opacity=".68"/>
      <path d="M1 48C61 48 83 82 143 79S212 63 243 75M1 46C78 48 83 82 143 72S205 86 243 75" opacity=".37"/>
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
