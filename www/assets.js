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

    <!-- Winter miniature. All coordinates share the 180 × 192 glass and plinth. -->
    <clipPath id="globe-clip"><circle cx="90" cy="84" r="79.6"/></clipPath>
    <clipPath id="snow-border">
      <path clip-rule="evenodd" d="M4 3H176V151H4Z M50 24H130a16 16 0 0 1 16 16v20a16 16 0 0 1-16 16H50a16 16 0 0 1-16-16V40a16 16 0 0 1 16-16Z"/>
    </clipPath>
    <radialGradient id="winter-dome" cx=".49" cy=".38" r=".59">
      <stop stop-color="var(--lens)"/><stop offset=".54" stop-color="var(--sky)"/>
      <stop offset=".79" stop-color="var(--prism)"/><stop offset=".94" stop-color="var(--rim)"/>
      <stop offset="1" stop-color="#346177"/>
    </radialGradient>
    <radialGradient id="winter-glaze" cx=".5" cy=".48" r=".52">
      <stop offset=".72" stop-color="#d8eeff" stop-opacity="0"/>
      <stop offset=".89" stop-color="#cfeaff" stop-opacity=".09"/>
      <stop offset=".974" stop-color="#e7faff" stop-opacity=".53"/>
      <stop offset="1" stop-color="#6faec4" stop-opacity=".4"/>
    </radialGradient>
    <radialGradient id="winter-shade">
      <stop stop-color="#142135" stop-opacity=".76"/><stop offset="1" stop-color="#172131" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="winter-light">
      <stop stop-color="#fff7a2"/><stop offset=".34" stop-color="#ffc24d" stop-opacity=".86"/>
      <stop offset="1" stop-color="#ff8d18" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="winter-drift" x2=".18" y2="1">
      <stop stop-color="white"/><stop offset=".5" stop-color="#d4ecff"/><stop offset="1" stop-color="#86a9c9"/>
    </linearGradient>
    <linearGradient id="fir-needles" x2=".85" y2=".38">
      <stop stop-color="#5acaac"/><stop offset=".5" stop-color="#18826d"/><stop offset="1" stop-color="#083d3c"/>
    </linearGradient>
    <linearGradient id="plinth-wood">
      <stop stop-color="#170f0d"/><stop offset=".08" stop-color="#573021"/>
      <stop offset=".25" stop-color="#95583b"/><stop offset=".46" stop-color="#522719"/>
      <stop offset=".76" stop-color="#321e19"/><stop offset=".94" stop-color="#633726"/>
      <stop offset="1" stop-color="#231714"/>
    </linearGradient>
    <linearGradient id="plinth-gold" x1="0" y1=".5" x2="1" y2=".45">
      <stop stop-color="#84553a"/><stop offset=".12" stop-color="#efbf78"/><stop offset=".2" stop-color="#fff4c0"/>
      <stop offset=".38" stop-color="#cb934f"/><stop offset=".64" stop-color="#eabe81"/>
      <stop offset=".81" stop-color="#916034"/><stop offset=".94" stop-color="#f1cd8f"/><stop offset="1" stop-color="#845236"/>
    </linearGradient>
    <g id="winter-plinth">
      <path d="M40 152Q90 157 140 152L148 177H32Z" fill="url(#plinth-wood)"/>
      <path d="M41 155q49 8 98 0l3 10c-8-7-89 2-104-3Z" fill="#170a06" opacity=".42"/>
      <path d="M37 165q28 3 44 2m20 5q23-1 41-4m-106 2q13 2 21 2m66-10 16-2" fill="none" stroke="#ffc891" opacity=".22"/>
      <path d="M35 171c24 7 86 7 110 0l6 7v4c-21 9-101 9-122 0v-4Z" fill="url(#plinth-wood)" stroke="#42271a"/>
      <path d="M34 171c26 7 86 7 112 0l2 3c-16 8-100 8-116 0Z" fill="url(#plinth-gold)"/>
      <path d="M29 181q61 13 122 0" fill="none" stroke="url(#plinth-gold)" stroke-width="2"/>
      <path d="M38 149q52 9 104 0v6q-52 10-104 0Z" fill="url(#plinth-gold)" stroke="#8d552b" stroke-width=".8"/>
      <path d="M39 150q51 8.5 102 0" fill="none" stroke="#fff2bf" stroke-width="1.15"/>
      <path d="M41 154q49 8 98 0" fill="none" stroke="#905c2f" stroke-width="1.1"/>
      <rect x="66" y="162" width="48" height="13" rx="5" fill="url(#plinth-gold)" stroke="#523416" stroke-width=".8"/>
      <path d="M71 168.5h11m16 0h11M90 163.5v10m-4.3-7.5 8.6 5m-8.6 0 8.6-5m-6-1.2L90 166l1.7-1.2m-3.4 7.4L90 171l1.7 1.2"
        stroke="#704220" stroke-width="1.15" fill="none" stroke-linecap="round"/>
    </g>
    <path id="fir-silhouette" d="M0 0-4 8l2-1-4 7 3-1-5 8 5-1-7 9h20l-7-9 5 1-5-8 3 1-4-7 2 1Z"/>
    <g id="winter-hills">
      <path d="M0 115Q41 95 74 108T148 103L181 91V164H0Z" fill="#7798b2" opacity=".48"/>
      <g fill="var(--woods)">
        <use href="#fir-silhouette" transform="translate(21 86) scale(.95 1.34)"/>
        <use href="#fir-silhouette" transform="translate(32 99) scale(.8)"/>
        <use href="#fir-silhouette" transform="translate(95 98) scale(.75)"/>
        <use href="#fir-silhouette" transform="translate(149 95) scale(.95)"/>
        <use href="#fir-silhouette" transform="translate(160 81) scale(1 1.34)"/>
      </g>
      <path d="M0 117Q30 110 52 117T114 119Q149 109 185 118V172H0Z" fill="#95b6cf"/>
      <path d="M0 109Q27 116 64 126L146 131 188 110V165H0Z" fill="url(#winter-drift)"/>
    </g>
    <path id="winter-bank" d="M0 135Q43 118 79 126T145 124L181 119V173H0Z" fill="url(#winter-drift)"/>
    <g id="winter-window">
      <circle r="12" fill="url(#winter-light)" opacity=".74"/>
      <rect x="-4.8" y="-5.3" width="9.6" height="10.6" fill="#fff1a0" stroke="#62301b" stroke-width="1.15" rx="1"/>
      <path d="M0-5V5M-4 0h8" stroke="#ae6225" stroke-width="1.1"/>
      <path d="M-5.6 5.7h11" stroke="#ffeacf" stroke-linecap="round" stroke-width="1.6"/>
    </g>
    <g id="winter-cottage" stroke-linejoin="round">
      <ellipse cx="67" cy="131" rx="38" ry="5" fill="url(#winter-shade)"/>
      <path d="M39 109 56 90l18 19v23H39Z" fill="#955128"/>
      <path d="M73 108l25-1v21l-25 4Z" fill="#60321f"/>
      <g fill="none" stroke="#40231b" stroke-width="1" opacity=".55">
        <path d="M46 104h20m-24 4h27m-29 4h33l24-2m-57 6h33l24-2m-57 6h33l24-2m-57 6h33l24-2m-57 6h33l24-3"/>
        <path d="M40 108v24m32-22v22m25-22v18" stroke-width="2.5"/>
      </g>
      <path d="M50.4 131v-12c0-7 11.2-7 11.2 0v12" fill="#432222" stroke="#c37c38"/>
      <path d="M53 123v-4q3-5 6 0v4Z" fill="#ffbc54"/>
      <circle cx="59" cy="126" r=".85" fill="#f0c580"/>
      <use href="#winter-window" transform="translate(45.5 120) scale(.84)"/>
      <use href="#winter-window" transform="translate(66.6 120) scale(.84)"/>
      <use href="#winter-window" transform="translate(84 118.7) skewY(-7)"/>
      <circle cx="56" cy="105" r="9" fill="url(#winter-light)"/>
      <circle cx="56" cy="105" r="3.6" fill="#ffec85" stroke="#7e401c" stroke-width="1.3"/>
      <path d="M56 101.6v6.8m-3.5-3.4h7" stroke="#9d561d" stroke-width="1.05"/>
      <path d="M33 112 56 84l27 2 21 23-28 4-20-22-19 23Z" fill="#4f2e23"/>
      <path d="M56 86l28 .5 20 21-28 3Z" fill="url(#winter-drift)"/>
      <path d="M35 109 56 84l27 1 19 20q-5 2-8 .8l-8 1q-4 1-10 .2L56 84" fill="#f8fcff" stroke="#f8fcff" stroke-width="5.6" stroke-linecap="round"/>
      <path d="M73 109q5 4 8 .1 6 2 8-1 4 2 8-1 4 1 6-.6" stroke="#d4eafa" stroke-width="2.1" stroke-linecap="round" fill="none"/>
      <path d="M78 93V80h8v16Z" fill="#8d452e"/><path d="M83 82h3v14l-3-1Z" fill="#673522"/>
      <path d="M76.5 81q5-2 11 0m-11 12q3 2 11 2" stroke="#fff" stroke-width="3.6" fill="none" stroke-linecap="round"/>
      <path d="M30 134q6-6 13-4 4-1 10 3 4-3 10-2 5-4 13 0 8-5 16-4l9 4-12 4Z" fill="#f1faff"/>
      <ellipse cx="56" cy="133" rx="13" ry="3.6" fill="url(#winter-light)" opacity=".5"/>
    </g>
    <g id="fir-bough">
      <path d="M0-18Q-9-7-23-2q1 3 7 3l-2 2q5 1 10-1l-2 3Q-3 4 0 3q7 3 11 2l-2-3q6 3 10 1l-1-2q6 .5 6-3Q9-7 0-18Z" fill="url(#fir-needles)"/>
      <path d="M0-19Q-6-10-24-3q3 4 8 1 3 3 8-1 5 4 11 0 6 4 9 0 5 3 11 0Q7-9 0-19Z" fill="url(#winter-drift)"/>
      <path d="M-21-4q7 3 13-3 6 3 11-1 8 5 14 3Q7-11 0-18Q-7-10-21-4Z" fill="#fff"/>
    </g>
    <g id="fir-lamp">
      <circle r="5.5" fill="url(#winter-light)"/>
      <circle r="1.3" fill="#fff7ba"/>
    </g>
    <g id="globe-tree">
      <ellipse cx="118" cy="135" rx="28" ry="5" fill="url(#winter-shade)" opacity=".95"/>
      <path d="M115 124h6v11h-6Z" fill="#533826"/>
      <use href="#fir-bough" transform="translate(118 127)"/>
      <use href="#fir-bough" transform="translate(118 116) scale(.82 .94)"/>
      <use href="#fir-bough" transform="translate(118 106) scale(.65 .82)"/>
      <use href="#fir-bough" transform="translate(118 97) scale(.44 .78)"/>
      <g fill="#d74434">
        <circle cx="111" cy="98" r="1.8"/><circle cx="126" cy="107" r="2"/>
        <circle cx="112" cy="119" r="2.1"/><circle cx="133" cy="128" r="2.1"/>
        <circle cx="102" cy="126" r="1.8"/>
      </g>
      <use href="#fir-lamp" x="122" y="98"/><use href="#fir-lamp" x="116" y="108"/>
      <use href="#fir-lamp" x="106" y="115"/><use href="#fir-lamp" x="123" y="117"/>
      <use href="#fir-lamp" x="131" y="115"/><use href="#fir-lamp" x="111" y="127"/>
      <use href="#fir-lamp" x="121" y="129"/><use href="#fir-lamp" x="138" y="126"/>
      <circle cx="118" cy="82" r="11" fill="url(#winter-light)" opacity=".76"/>
      <path d="m118 75 1.9 4.7 5 .3-3.8 3.3 1.2 4.7-4.3-2.6-4.3 2.6 1.2-4.7-3.8-3.3 5-.3Z" fill="#ffef9f" stroke="#eea72b" stroke-width=".86"/>
    </g>
    <g id="winter-foreground">
      <path d="M23 130Q55 133 71 138T111 136Q136 130 153 127V167H23Z" fill="url(#winter-drift)"/>
      <path d="M18 135Q47 128 74 139T147 138Q114 158 62 153Z" fill="url(#winter-drift)"/>
      <path d="M32 136Q60 130 91 146Q53 135 32 136Z" fill="#fff" opacity=".86"/>
      <path d="M62 135h3m2 2h4m1 2h2m3 3h4m4 2h2" stroke="#86aec6" stroke-linecap="round" opacity=".6"/>
    </g>
    <g id="globe-shine">
      <path d="M13 81A77 77 0 0 1 150 36Q72-17 13 81Z" fill="url(#sphere-reflection)" opacity=".8"/>
      <path d="M24 49Q37 23 68 15Q38 29 32 53Z" fill="url(#sphere-reflection)" opacity=".88"/>
      <path d="M16 80q-1 20 9 34m119-78q10 10 12 21" fill="none" stroke="#fff" stroke-linecap="round" stroke-width="2.6" opacity=".59"/>
      <ellipse cx="46" cy="25" rx="19" ry="8" fill="url(#caustic)" transform="rotate(-32 46 25)"/>
      <path d="M148 111q15-10 14-56 11 60-33 79Z" fill="url(#sphere-reflection)" opacity=".63"/>
    </g>
    <g id="globe-rim" fill="none" stroke-linecap="round">
      <circle cx="90" cy="84" r="80" fill="url(#winter-glaze)" stroke="url(#sphere-lip)" stroke-width="1.3"/>
      <circle cx="90" cy="84" r="77" stroke="#f2feff" opacity=".38"/>
      <path d="M14 62A79 79 0 0 1 101 6M165 67Q172 107 141 139" stroke="#fff" stroke-width="1.6" opacity=".85"/>
      <path d="M23 51Q29 36 47 24M155 116Q149 128 137 137" stroke="#fff" stroke-width="2.8" opacity=".87"/>
    </g>
    <!-- A shared, irregular cloud of points. The three depth planes spin at different speeds. -->
    <path id="snow-crystals" fill="none" stroke="currentColor" stroke-linecap="round"
      d="M-59 0h.1m8-19h.1m13 26h.1m9-24h.1m12 14h.1m-4 22h.1m16-9h.1m6-28h.1m10 39h.1m2-24h.1m8-14h.1m6 31h.1m10-17h.1m7-14h.1m11 24h.1m6-10h.1M-45 19h.1m43 7h.1m40-2h.1"/>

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

    <!-- D2K. The raised mitten pivots at the shoulder independently of the body. -->
    <radialGradient id="frost-velvet" cx=".31" cy=".25" r=".78">
      <stop stop-color="#fff"/><stop offset=".49" stop-color="#f7fcff"/>
      <stop offset=".85" stop-color="#c7deed"/><stop offset="1" stop-color="#86aac6"/>
    </radialGradient>
    <symbol id="thrower" viewBox="0 0 40 40" stroke-linecap="round" stroke-linejoin="round">
      <ellipse cx="17" cy="37.5" rx="16" ry="1.7" fill="#86abc2" opacity=".5"/>
      <path d="M9 29 3 24m2 2-3 1m3-1-.3-3.1" stroke="#8f633d" stroke-width="1.65" fill="none"/>
      <g stroke="#829fb7" stroke-width=".8" fill="url(#frost-velvet)">
        <path d="M17 18C5 18 1 37 12 37h10c11-1 7-19-5-19Z"/>
        <ellipse cx="17" cy="15.6" rx="8.8" ry="8"/>
      </g>
      <g fill="#243340">
        <circle cx="16" cy="14.7" r="1.17"/><circle cx="22.3" cy="14.5" r="1"/>
        <circle cx="19.9" cy="27.5" r="1.2"/><circle cx="20.3" cy="32" r="1.25"/>
      </g>
      <circle cx="13.8" cy="17" r="1.65" fill="#ffa08a" opacity=".67"/>
      <path d="m19 15.1 9 1.4-9 1.6q-1.5-1.5 0-3" fill="#ff8b21"/>
      <path d="M17 19q2.8 1.6 5.1-.1" fill="none" stroke="#604337" stroke-width="1.05"/>
      <path d="M13.2 21c-.3 4.6-2 7.3-5 9.4l3.9 2.4c3.2-2.9 4.2-6.7 4.1-10.8" fill="#d64042"/>
      <path d="M10.3 20q7.6 3.2 13.2.1l1.4 3.3c-4 2.5-10.4 2.3-16-.5Z" fill="#f1554a"/>
      <path d="M8 12Q6.8 3 17 4q5 .1 7.7 5.5" fill="#e34242"/>
      <circle cx="9" cy="4" r="3" fill="url(#frost-velvet)" stroke="#829fb7" stroke-width=".7"/>
      <path d="M7.2 11q6-3.1 17.6-3.6l.8 3c-6.3.1-12.8 1.2-18 3.5Z" fill="#ff6b54" stroke="#c33933" stroke-width=".8"/>
      <path d="m12 28.6 2.4 1.6m-1-20.1.7 2m3.5-2.9.6 2" stroke="#ffe1ad" stroke-width="1.4"/>
    </symbol>
    <g id="throw-mitten" stroke-linecap="round">
      <path d="m24 27 9-4" stroke="#946544" stroke-width="1.7"/>
      <path d="M31.8 25.5c-1.4-4.7-.7-6.5.7-6.5.9 0 1.4.9 1.5 1.9 4.1-2.8 6.7 2.9 2.3 4l-3 .6Z" fill="#ed4f48"/>
      <path d="m30.6 22.3 1.4 3.4" stroke="#f7eadb" stroke-width="2.1"/>
    </g>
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
