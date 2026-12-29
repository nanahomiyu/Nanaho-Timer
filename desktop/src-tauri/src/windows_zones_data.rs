//! Windows time-zone key names to IANA zones (generated, do not edit).
//!
//! Source: Unicode CLDR release-49, common/supplemental/windowsZones.xml, with
//! CLDR ids replaced by current IANA names from common/bcp47/timezone.xml.
//! CLDR data is licensed under the Unicode License v3, included verbatim.

pub const CLDR_SOURCE: &str = "release-49";

/// One zone per line: `key name;primary zone;TERRITORY=zone;...`. A territory
/// is listed only where its zone differs from the primary one.
pub const WINDOWS_ZONES: &str = "\
AUS Central Standard Time;Australia/Darwin\n\
AUS Eastern Standard Time;Australia/Sydney\n\
Afghanistan Standard Time;Asia/Kabul\n\
Alaskan Standard Time;America/Anchorage\n\
Alberta Standard Time;America/Edmonton\n\
Aleutian Standard Time;America/Adak\n\
Altai Standard Time;Asia/Barnaul\n\
Arab Standard Time;Asia/Riyadh;BH=Asia/Bahrain;KW=Asia/Kuwait;QA=Asia/Qatar;YE=Asia/Aden\n\
Arabian Standard Time;Asia/Dubai;OM=Asia/Muscat;ZZ=Etc/GMT-4\n\
Arabic Standard Time;Asia/Baghdad\n\
Argentina Standard Time;America/Argentina/Buenos_Aires\n\
Astrakhan Standard Time;Europe/Astrakhan\n\
Atlantic Standard Time;America/Halifax;BM=Atlantic/Bermuda;GL=America/Thule\n\
Aus Central W. Standard Time;Australia/Eucla\n\
Azerbaijan Standard Time;Asia/Baku\n\
Azores Standard Time;Atlantic/Azores;GL=America/Scoresbysund\n\
Bahia Standard Time;America/Bahia\n\
Bangladesh Standard Time;Asia/Dhaka;BT=Asia/Thimphu\n\
Belarus Standard Time;Europe/Minsk\n\
Bougainville Standard Time;Pacific/Bougainville\n\
British Columbia Standard Time;America/Vancouver\n\
Canada Central Standard Time;America/Regina\n\
Cape Verde Standard Time;Atlantic/Cape_Verde;ZZ=Etc/GMT+1\n\
Caucasus Standard Time;Asia/Yerevan\n\
Cen. Australia Standard Time;Australia/Adelaide\n\
Central America Standard Time;America/Guatemala;BZ=America/Belize;CR=America/Costa_Rica;EC=Pacific/Galapagos;HN=America/Tegucigalpa;NI=America/Managua;SV=America/El_Salvador;ZZ=Etc/GMT+6\n\
Central Asia Standard Time;Asia/Bishkek;AQ=Antarctica/Vostok;CN=Asia/Urumqi;IO=Indian/Chagos;ZZ=Etc/GMT-6\n\
Central Brazilian Standard Time;America/Cuiaba\n\
Central Europe Standard Time;Europe/Budapest;AL=Europe/Tirane;CZ=Europe/Prague;ME=Europe/Podgorica;RS=Europe/Belgrade;SI=Europe/Ljubljana;SK=Europe/Bratislava\n\
Central European Standard Time;Europe/Warsaw;BA=Europe/Sarajevo;HR=Europe/Zagreb;MK=Europe/Skopje\n\
Central Pacific Standard Time;Pacific/Guadalcanal;AQ=Antarctica/Casey;FM=Pacific/Pohnpei;NC=Pacific/Noumea;VU=Pacific/Efate;ZZ=Etc/GMT-11\n\
Central Standard Time;America/Chicago;CA=America/Rankin_Inlet;MX=America/Matamoros\n\
Central Standard Time (Mexico);America/Mexico_City\n\
Chatham Islands Standard Time;Pacific/Chatham\n\
China Standard Time;Asia/Shanghai;HK=Asia/Hong_Kong;MO=Asia/Macau\n\
Cuba Standard Time;America/Havana\n\
Dateline Standard Time;Etc/GMT+12\n\
E. Africa Standard Time;Africa/Nairobi;AQ=Antarctica/Syowa;DJ=Africa/Djibouti;ER=Africa/Asmara;ET=Africa/Addis_Ababa;KM=Indian/Comoro;MG=Indian/Antananarivo;SO=Africa/Mogadishu;TZ=Africa/Dar_es_Salaam;UG=Africa/Kampala;YT=Indian/Mayotte;ZZ=Etc/GMT-3\n\
E. Australia Standard Time;Australia/Brisbane\n\
E. Europe Standard Time;Europe/Chisinau\n\
E. South America Standard Time;America/Sao_Paulo\n\
Easter Island Standard Time;Pacific/Easter\n\
Eastern Standard Time;America/New_York;BS=America/Nassau;CA=America/Toronto\n\
Eastern Standard Time (Mexico);America/Cancun\n\
Egypt Standard Time;Africa/Cairo\n\
Ekaterinburg Standard Time;Asia/Yekaterinburg\n\
FLE Standard Time;Europe/Kyiv;AX=Europe/Mariehamn;BG=Europe/Sofia;EE=Europe/Tallinn;FI=Europe/Helsinki;LT=Europe/Vilnius;LV=Europe/Riga\n\
Fiji Standard Time;Pacific/Fiji\n\
GMT Standard Time;Europe/London;ES=Atlantic/Canary;FO=Atlantic/Faroe;GG=Europe/Guernsey;IE=Europe/Dublin;IM=Europe/Isle_of_Man;JE=Europe/Jersey;PT=Europe/Lisbon\n\
GTB Standard Time;Europe/Bucharest;CY=Asia/Nicosia;GR=Europe/Athens\n\
Georgian Standard Time;Asia/Tbilisi\n\
Greenland Standard Time;America/Nuuk\n\
Greenwich Standard Time;Atlantic/Reykjavik;BF=Africa/Ouagadougou;CI=Africa/Abidjan;GH=Africa/Accra;GL=America/Danmarkshavn;GM=Africa/Banjul;GN=Africa/Conakry;GW=Africa/Bissau;LR=Africa/Monrovia;ML=Africa/Bamako;MR=Africa/Nouakchott;SH=Atlantic/St_Helena;SL=Africa/Freetown;SN=Africa/Dakar;TG=Africa/Lome\n\
Haiti Standard Time;America/Port-au-Prince\n\
Hawaiian Standard Time;Pacific/Honolulu;CK=Pacific/Rarotonga;PF=Pacific/Tahiti;ZZ=Etc/GMT+10\n\
India Standard Time;Asia/Kolkata\n\
Iran Standard Time;Asia/Tehran\n\
Israel Standard Time;Asia/Jerusalem\n\
Jordan Standard Time;Asia/Amman\n\
Kaliningrad Standard Time;Europe/Kaliningrad\n\
Korea Standard Time;Asia/Seoul\n\
Libya Standard Time;Africa/Tripoli\n\
Line Islands Standard Time;Pacific/Kiritimati;ZZ=Etc/GMT-14\n\
Lord Howe Standard Time;Australia/Lord_Howe\n\
Magadan Standard Time;Asia/Magadan\n\
Magallanes Standard Time;America/Punta_Arenas\n\
Manitoba Standard Time;America/Winnipeg\n\
Marquesas Standard Time;Pacific/Marquesas\n\
Mauritius Standard Time;Indian/Mauritius;RE=Indian/Reunion;SC=Indian/Mahe\n\
Middle East Standard Time;Asia/Beirut\n\
Montevideo Standard Time;America/Montevideo\n\
Morocco Standard Time;Africa/Casablanca;EH=Africa/El_Aaiun\n\
Mountain Standard Time;America/Denver;CA=America/Cambridge_Bay;MX=America/Ciudad_Juarez\n\
Mountain Standard Time (Mexico);America/Mazatlan\n\
Myanmar Standard Time;Asia/Yangon;CC=Indian/Cocos\n\
N. Central Asia Standard Time;Asia/Novosibirsk\n\
Namibia Standard Time;Africa/Windhoek\n\
Nepal Standard Time;Asia/Kathmandu\n\
New Zealand Standard Time;Pacific/Auckland;AQ=Antarctica/McMurdo\n\
Newfoundland Standard Time;America/St_Johns\n\
Norfolk Standard Time;Pacific/Norfolk\n\
North Asia East Standard Time;Asia/Irkutsk\n\
North Asia Standard Time;Asia/Krasnoyarsk\n\
North Korea Standard Time;Asia/Pyongyang\n\
Omsk Standard Time;Asia/Omsk\n\
Pacific SA Standard Time;America/Santiago\n\
Pacific Standard Time;America/Los_Angeles\n\
Pacific Standard Time (Mexico);America/Tijuana\n\
Pakistan Standard Time;Asia/Karachi\n\
Paraguay Standard Time;America/Asuncion\n\
Qyzylorda Standard Time;Asia/Qyzylorda\n\
Romance Standard Time;Europe/Paris;BE=Europe/Brussels;DK=Europe/Copenhagen;ES=Europe/Madrid\n\
Russia Time Zone 10;Asia/Srednekolymsk\n\
Russia Time Zone 11;Asia/Kamchatka\n\
Russia Time Zone 3;Europe/Samara\n\
Russian Standard Time;Europe/Moscow;UA=Europe/Simferopol\n\
SA Eastern Standard Time;America/Cayenne;AQ=Antarctica/Rothera;BR=America/Fortaleza;FK=Atlantic/Stanley;SR=America/Paramaribo;ZZ=Etc/GMT+3\n\
SA Pacific Standard Time;America/Bogota;BR=America/Rio_Branco;CA=America/Atikokan;EC=America/Guayaquil;JM=America/Jamaica;KY=America/Cayman;PA=America/Panama;PE=America/Lima;ZZ=Etc/GMT+5\n\
SA Western Standard Time;America/La_Paz;AG=America/Antigua;AI=America/Anguilla;AW=America/Aruba;BB=America/Barbados;BL=America/St_Barthelemy;BQ=America/Kralendijk;BR=America/Manaus;CA=America/Blanc-Sablon;CW=America/Curacao;DM=America/Dominica;DO=America/Santo_Domingo;GD=America/Grenada;GP=America/Guadeloupe;GY=America/Guyana;KN=America/St_Kitts;LC=America/St_Lucia;MF=America/Marigot;MQ=America/Martinique;MS=America/Montserrat;PR=America/Puerto_Rico;SX=America/Lower_Princes;TT=America/Port_of_Spain;VC=America/St_Vincent;VG=America/Tortola;VI=America/St_Thomas;ZZ=Etc/GMT+4\n\
SE Asia Standard Time;Asia/Bangkok;AQ=Antarctica/Davis;CX=Indian/Christmas;ID=Asia/Jakarta;KH=Asia/Phnom_Penh;LA=Asia/Vientiane;VN=Asia/Ho_Chi_Minh;ZZ=Etc/GMT-7\n\
Saint Pierre Standard Time;America/Miquelon\n\
Sakhalin Standard Time;Asia/Sakhalin\n\
Samoa Standard Time;Pacific/Apia\n\
Sao Tome Standard Time;Africa/Sao_Tome\n\
Saratov Standard Time;Europe/Saratov\n\
Singapore Standard Time;Asia/Singapore;BN=Asia/Brunei;ID=Asia/Makassar;MY=Asia/Kuala_Lumpur;PH=Asia/Manila;ZZ=Etc/GMT-8\n\
South Africa Standard Time;Africa/Johannesburg;BI=Africa/Bujumbura;BW=Africa/Gaborone;CD=Africa/Lubumbashi;LS=Africa/Maseru;MW=Africa/Blantyre;MZ=Africa/Maputo;RW=Africa/Kigali;SZ=Africa/Mbabane;ZM=Africa/Lusaka;ZW=Africa/Harare;ZZ=Etc/GMT-2\n\
South Sudan Standard Time;Africa/Juba\n\
Sri Lanka Standard Time;Asia/Colombo\n\
Sudan Standard Time;Africa/Khartoum\n\
Syria Standard Time;Asia/Damascus\n\
Taipei Standard Time;Asia/Taipei\n\
Tasmania Standard Time;Australia/Hobart\n\
Tocantins Standard Time;America/Araguaina\n\
Tokyo Standard Time;Asia/Tokyo;ID=Asia/Jayapura;PW=Pacific/Palau;TL=Asia/Dili;ZZ=Etc/GMT-9\n\
Tomsk Standard Time;Asia/Tomsk\n\
Tonga Standard Time;Pacific/Tongatapu\n\
Transbaikal Standard Time;Asia/Chita\n\
Turkey Standard Time;Europe/Istanbul\n\
Turks And Caicos Standard Time;America/Grand_Turk\n\
US Eastern Standard Time;America/Indiana/Indianapolis\n\
US Mountain Standard Time;America/Phoenix;CA=America/Creston;MX=America/Hermosillo;ZZ=Etc/GMT+7\n\
UTC;Etc/UTC\n\
UTC+12;Etc/GMT-12;KI=Pacific/Tarawa;MH=Pacific/Majuro;NR=Pacific/Nauru;TV=Pacific/Funafuti;UM=Pacific/Wake;WF=Pacific/Wallis\n\
UTC+13;Etc/GMT-13;KI=Pacific/Kanton;TK=Pacific/Fakaofo\n\
UTC-02;Etc/GMT+2;BR=America/Noronha;GS=Atlantic/South_Georgia\n\
UTC-08;Etc/GMT+8;PN=Pacific/Pitcairn\n\
UTC-09;Etc/GMT+9;PF=Pacific/Gambier\n\
UTC-11;Etc/GMT+11;AS=Pacific/Pago_Pago;NU=Pacific/Niue;UM=Pacific/Midway\n\
Ulaanbaatar Standard Time;Asia/Ulaanbaatar\n\
Venezuela Standard Time;America/Caracas\n\
Vladivostok Standard Time;Asia/Vladivostok\n\
Volgograd Standard Time;Europe/Volgograd\n\
W. Australia Standard Time;Australia/Perth\n\
W. Central Africa Standard Time;Africa/Lagos;AO=Africa/Luanda;BJ=Africa/Porto-Novo;CD=Africa/Kinshasa;CF=Africa/Bangui;CG=Africa/Brazzaville;CM=Africa/Douala;DZ=Africa/Algiers;GA=Africa/Libreville;GQ=Africa/Malabo;NE=Africa/Niamey;TD=Africa/Ndjamena;TN=Africa/Tunis;ZZ=Etc/GMT-1\n\
W. Europe Standard Time;Europe/Berlin;AD=Europe/Andorra;AT=Europe/Vienna;CH=Europe/Zurich;GI=Europe/Gibraltar;IT=Europe/Rome;LI=Europe/Vaduz;LU=Europe/Luxembourg;MC=Europe/Monaco;MT=Europe/Malta;NL=Europe/Amsterdam;NO=Europe/Oslo;SE=Europe/Stockholm;SJ=Arctic/Longyearbyen;SM=Europe/San_Marino;VA=Europe/Vatican\n\
W. Mongolia Standard Time;Asia/Hovd\n\
West Asia Standard Time;Asia/Tashkent;AQ=Antarctica/Mawson;KZ=Asia/Oral;MV=Indian/Maldives;TF=Indian/Kerguelen;TJ=Asia/Dushanbe;TM=Asia/Ashgabat;ZZ=Etc/GMT-5\n\
West Bank Standard Time;Asia/Hebron\n\
West Pacific Standard Time;Pacific/Port_Moresby;AQ=Antarctica/DumontDUrville;FM=Pacific/Chuuk;GU=Pacific/Guam;MP=Pacific/Saipan;ZZ=Etc/GMT-10\n\
Yakutsk Standard Time;Asia/Yakutsk\n\
Yukon Standard Time;America/Whitehorse\n\
";

/// The LICENSE file of that CLDR release.
pub const CLDR_LICENSE: &str = r#"COPYRIGHT AND PERMISSION NOTICE

Copyright © 2001–2026 Unicode, Inc.

Unicode Technical Standard #35, Unicode Locale Data Markup Language
(LDML) made available in this repository is protected by copyright, and
permission must be obtained from Unicode, Inc. prior to any
reproduction, modification, or other use not permitted by the Unicode
Terms of Use <https://www.unicode.org/copyright.html>. Specifically, you
may make copies of this publication and may annotate and translate it
solely for personal or internal business purposes and not for public
distribution, provided that any such permitted copies and modifications
fully reproduce all copyright and other legal notices contained in the
original. You may not make copies of or modifications to this
publication for public distribution, or incorporate it in whole or in
part into any product or publication without the express written
permission of Unicode. Notwithstanding the foregoing, you may within
this repository provide comments and propose changes to this standard
and may make copies/forks solely for such purposes provided that you
reproduce this copyright notice and these terms of use in any such
copy/fork.

All other content in this repo is released under UNICODE LICENSE V3

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.

SPDX-License-Identifier: Unicode-3.0
"#;
