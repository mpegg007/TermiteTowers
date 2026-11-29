<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/netalertx-evidence-20261117.md % -->
<!-- %ccm_git_object_id: plans/netalertx-evidence-20261117.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# NetAlertX evidence worksheet

Generated 2026-11-16 20:05 EST by `scripts/netalertx/harvest_evidence.py`.

The proposed columns are derived from HAL: the integration config entry supplies
the IP and the device, the area registry supplies the room, and the naming
standard supplies the shape. `confirmed` means HAL gave both identity and room;
`probable` means it did not, and the row needs a human. Rows with no proposal
have no HAL presence at all and are left deliberately blank rather than guessed.

Name states: `placeholder` = `(name not found)`, `ddns` = a Kea DDNS name that is
just the IP, `user` = typed by a human and never to be overwritten, `named` = a
real name already in place.

## 192.168.1.x — 47 devices, 38 without a real name, 17 proposed by HAL

| IP | MAC | Vendor | State | Current name | HAL integration | HAL device | HAL area | DNS top domains | **proposed name** | type | location | group | confidence | conflict |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 192.168.1.1 | `e0:46:9a:24:c7:30` | NETGEAR | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |
| 192.168.1.10 | `a0:ad:9f:32:3c:d5` | ASUSTek COMPUTER INC. | placeholder | (name not found) | - | - | - | google.com (77209), resolver1.opendns.com (1565), standards-oui.ieee.org (790) | - | - | - | - | - | - |
| 192.168.1.32 | `d8:32:14:f4:ab:84` | Tenda Technology Co.,Ltd.D | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |
| 192.168.1.82 | `00:12:12:a5:4d:80` | PLUS Corporation | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |
| 192.168.1.84 | `00:e0:f8:21:97:0d` | DICNA CONTROL AB | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |
| 192.168.1.101 | `cc:8c:bf:4d:6b:6c` | Tuya Smart Inc. | ddns | dhcp-192-168-1-101.kea.tt.omp | tuya_local | tl.bsmt.globe3.frontBenchLights | Basement | a3-us.lifeaiot.com (3986), m3-us.lifeaiot.com (1886), h3.iot-dns.com (464) | bulb-tuya01-basement | bulb | basement | iot | confirmed | - |
| 192.168.1.102 | `cc:8c:bf:49:cc:37` | Tuya Smart Inc. | ddns | dhcp-192-168-1-102.kea.tt.omp | tuya_local | tl.bsmt.globe1.woodTableLights | Basement | a3-us.lifeaiot.com (5235), m3-us.lifeaiot.com (2115), h3.iot-dns.com (349) | bulb-tuya02-basement | bulb | basement | iot | confirmed | - |
| 192.168.1.103 | `cc:8c:bf:4d:50:b2` | Tuya Smart Inc. | ddns | dhcp-192-168-1-103.kea.tt.omp | - | - | - | a3-us.lifeaiot.com (1932), m3-us.lifeaiot.com (644), h3.iot-dns.com (93) | - | - | - | - | - | - |
| 192.168.1.104 | `b4:e6:2d:54:45:6f` | Espressif Inc. | ddns | dhcp-192-168-1-104.kea.tt.omp | tuya_local | tl.Energy monitoring smartplug | Catio | m2.tuyaus.com (1550), a3.tuyaus.com (188) | plug-tuya-catio | plug | catio | iot | confirmed | - |
| 192.168.1.105 | `84:f3:eb:67:d4:55` | Espressif Inc. | ddns | dhcp-192-168-1-105.kea.tt.omp | tuya_local | tl.Energy monitoring smartplug | Laundry | m2.tuyaus.com (1710), a3.tuyaus.com (95) | plug-tuya-laundry | plug | laundry | iot | confirmed | - |
| 192.168.1.107 | `e8:db:84:d0:ea:87` | Espressif Inc. | ddns | dhcp-192-168-1-107.kea.tt.omp | tuya_local | Panel light | Bedroom | m2.tuyaus.com (1708), a3.tuyaus.com (274) | - | - | - | - | - | - |
| 192.168.1.109 | `84:f3:eb:26:77:2c` | Espressif Inc. | ddns | dhcp-192-168-1-109.kea.tt.omp | tuya_local | tl.Energy monitoring smartplug | Kitchen | m2.tuyaus.com (1391), a3.tuyaus.com (225) | plug-tuya-kitchen | plug | kitchen | iot | confirmed | - |
| 192.168.1.110 | `00:2a:2a:5c:1a:bc` | (Unknown) | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |
| 192.168.1.111 | `3c:61:05:df:98:2b` | Espressif Inc. | ddns | dhcp-192-168-1-111.kea.tt.omp | tuya_local | Dimmer switch | Living Room | m2.tuyaus.com (1346), a3.tuyaus.com (233) | switch-tuya-living | switch | living | iot | confirmed | - |
| 192.168.1.113 | `b4:e6:2a:2b:a8:c9` | LG Innotek | named | qca4002.kea.tt.omp | - | - | - | aic.lgthinq.com (1970) | - | - | - | - | - | - |
| 192.168.1.114 | `b8:2c:a0:75:a2:a4` | Resideo | named | gateway75a2a4.kea.tt.omp | - | - | - | lyric.alarmnet.com (76), tccprod01.honeywell.com (67), tccprod02.honeywell.com (50) | - | - | - | - | - | - |
| 192.168.1.115 | `00:12:17:fb:02:55` | Cisco-Linksys, LLC | named | linksyspap.kea.tt.omp | - | - | - | - | - | - | - | - | - | - |
| 192.168.1.117 | `64:e8:33:8e:09:14` | Espressif Inc. | named | u-bolt-wifi.kea.tt.omp | - | - | - | a30xqtffg389ek-ats.iot.us-west-2.amazonaws.com (5121) | - | - | - | - | - | - |
| 192.168.1.118 | `3c:0b:59:24:43:b4` | Tuya Smart Inc. | ddns | dhcp-192-168-1-118.kea.tt.omp | tuya_local | tl.SB1.bathroom.RGBCW.lightbulb1 | Master Bath | h3-az.iot-dns.com (3561), m3-us.lifeaiot.com (854), a3-us.lifeaiot.com (150) | bulb-tuya-bath | bulb | bath | iot | probable | title says bath, area says masterbath |
| 192.168.1.119 | `84:f3:eb:ad:4e:78` | Espressif Inc. | ddns | dhcp-192-168-1-119.kea.tt.omp | tuya_local | library.pole.upper.RGBCW lightbulb | Library | mq.gw.tuyaus.com (3175), a.tuyaus.com (302) | bulb-tuya01-library | bulb | library | iot | confirmed | - |
| 192.168.1.120 | `3c:0b:59:29:0a:cb` | Tuya Smart Inc. | ddns | dhcp-192-168-1-120.kea.tt.omp | tuya_local | tl.bedroom.RGBCW.lightbulb2 | Bedroom | h3-az.iot-dns.com (3864), m3-us.lifeaiot.com (717), a3-us.lifeaiot.com (151) | bulb-tuya-bedroom | bulb | bedroom | iot | confirmed | - |
| 192.168.1.121 | `3c:0b:59:2f:9c:26` | Tuya Smart Inc. | ddns | dhcp-192-168-1-121.kea.tt.omp | tuya_local | tl.bsmt.RGBCW.lightbulb1 | Basement | h3-az.iot-dns.com (4943), m3-us.lifeaiot.com (843), a3-us.lifeaiot.com (206) | bulb-tuya03-basement | bulb | basement | iot | confirmed | - |
| 192.168.1.122 | `3c:0b:59:33:80:16` | Tuya Smart Inc. | ddns | dhcp-192-168-1-122.kea.tt.omp | - | - | - | h3-az.iot-dns.com (192), m3-us.lifeaiot.com (52), a3-us.lifeaiot.com (16) | - | - | - | - | - | - |
| 192.168.1.123 | `3c:0b:59:27:ff:a6` | Tuya Smart Inc. | ddns | dhcp-192-168-1-123.kea.tt.omp | - | - | - | h3-az.iot-dns.com (129), m3-us.lifeaiot.com (29), a3-us.lifeaiot.com (27) | - | - | - | - | - | - |
| 192.168.1.124 | `3c:0b:59:2f:81:64` | Tuya Smart Inc. | ddns | dhcp-192-168-1-124.kea.tt.omp | tuya_local | tl.office.RGBCW.lightbulb6 | Library | h3-az.iot-dns.com (3670), m3-us.lifeaiot.com (629), a3-us.lifeaiot.com (127) | bulb-tuya-office | bulb | office | iot | probable | title says office, area says library |
| 192.168.1.125 | `b4:e6:2d:54:43:c3` | Espressif Inc. | ddns | dhcp-192-168-1-125.kea.tt.omp | tuya_local | tl.office.emon.plug4 | Office | mq.gw.tuyaus.com (3680), a.tuyaus.com (1568) | plug-tuya-office | plug | office | iot | confirmed | - |
| 192.168.1.129 | `14:08:08:a5:14:d0` | Espressif Inc. | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |
| 192.168.1.130 | `00:4b:12:2d:c2:f4` | Espressif Inc. | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |
| 192.168.1.183 | `c0:74:ad:2d:61:91` | Grandstream Networks, Inc. | named | tt0uoip.kea.tt.omp | - | - | - | toronto4.voip.ms (16625), fm.grandstream.com (76), service.ipvideotalk.com (6) | - | - | - | - | - | - |
| 192.168.1.184 | `00:e0:f8:21:a2:4c` | DICNA CONTROL AB | named | ipcam.kea.tt.omp | - | - | - | www.hipcam.net (40) | - | - | - | - | - | - |
| 192.168.1.190 | `dc:66:72:e1:51:1f` | Samsung Electronics Co.,Lt | named | galaxy-tab-s2.kea.tt.omp | - | - | - | play.googleapis.com (572), geller-pa.googleapis.com (451), android.apis.google.com (266) | - | - | - | - | - | - |
| 192.168.1.191 | `f8:17:2d:2a:02:bc` | Tuya Smart Inc. | named | lwip0.kea.tt.omp | tuya_local | tl.Mister.P RGBCW Lightbulb | Living Room | m3-us.lifeaiot.com (2932), a3-us.lifeaiot.com (256) | bulb-tuya-living | bulb | living | iot | confirmed | - |
| 192.168.1.193 | `38:f7:3d:22:3f:a3` | Amazon Technologies Inc. | ddns | dhcp-192-168-1-193.kea.tt.omp | - | - | - | d3p8zr0ffa9t17.cloudfront.net (20259), api.amazonalexa.com (17339), web.diagnostic.network | - | - | - | - | - | - |
| 192.168.1.195 | `b4:e6:2d:18:5e:74` | Espressif Inc. | ddns | dhcp-192-168-1-195.kea.tt.omp | tuya_local | Main Hall | Hallway | m2.tuyaus.com (1241), a3.tuyaus.com (209) | - | - | - | - | - | - |
| 192.168.1.196 | `38:be:ab:91:d5:17` | AltoBeam Inc. | named | 108905306.kea.tt.omp | - | - | - | apis-us-west.cloudedge360.com (3876), us-cloudedge360-load-balancer-1113884727.us-east-2.e | - | - | - | - | - | - |
| 192.168.1.198 | `08:00:27:fa:11:f5` | PCS Systemtechnik GmbH | ddns | dhcp-192-168-1-198.kea.tt.omp | - | - | - | checkonline.home-assistant.io (22199), . (9750), us.iot.dreame.tech (3907) | - | - | - | - | - | - |
| 192.168.1.200 | `1e:0a:86:0f:42:6b` | (Unknown: locally administ | ddns | dhcp-192-168-1-200.kea.tt.omp | - | - | - | crashlyticsreports-pa.googleapis.com (6), device-api.urbanairship.com (4), www.google.com  | - | - | - | - | - | - |
| 192.168.1.202 | `f8:17:2d:29:fa:48` | Tuya Smart Inc. | ddns | dhcp-192-168-1-220.kea.tt.omp | tuya_local | Red Lady RGBCW lightbulb | Library | m3-us.lifeaiot.com (4915), a3-us.lifeaiot.com (301) | bulb-tuya02-library | bulb | library | iot | confirmed | - |
| 192.168.1.203 | `70:c9:32:d2:0c:6e` | Dreame Technology (Suzhou) | ddns | dhcp-192-168-1-216.kea.tt.omp | - | - | - | 10000.mt.us.iot.dreame.tech (259870), dreame-us-oss1d.iot.dreame.tech (5566), dreame-us-os | - | - | - | - | - | - |
| 192.168.1.205 | `00:88:09:0e:79:12` | (Unknown) | placeholder | (name not found) | - | - | - | clock.isc.org (178) | - | - | - | - | - | - |
| 192.168.1.207 | `b4:e6:2d:1e:0a:70` | Espressif Inc. | ddns | dhcp-192-168-1-207.kea.tt.omp | tuya_local | Dual switch | Library | mq.gw.tuyaus.com (3423), a.tuyaus.com (222) | switch-tuya-library | switch | library | iot | confirmed | - |
| 192.168.1.218 | `dc:4f:22:c9:88:6d` | Espressif Inc. | ddns | dhcp-192-168-1-218.kea.tt.omp | tuya_local | tl.USB 4way powerstrip | Cattic | mq.gw.tuyaus.com (3187), a.tuyaus.com (266) | plug-tuya-cattic | plug | cattic | iot | confirmed | - |
| 192.168.1.222 | `dc:4f:22:cb:6b:14` | Espressif Inc. | ddns | dhcp-192-168-1-222.kea.tt.omp | tuya_local | tl.USB 4way powerstrip | Master Bath | mq.gw.tuyaus.com (3491), a.tuyaus.com (200) | plug-tuya-masterbath | plug | masterbath | iot | confirmed | - |
| 192.168.1.241 | `b4:8a:0a:5f:b5:64` | Espressif Inc. | ddns | dhcp-192-168-1-217.kea.tt.omp | - | - | - | us.pool.ntp.org (1197), a2wz9c6y6mikoy-ats.iot.us-east-1.amazonaws.com (873) | - | - | - | - | - | - |
| 192.168.1.250 | `00:e0:4c:68:02:62` | REALTEK SEMICONDUCTOR CORP | ddns | dhcp-192-168-1-250.kea.tt.omp | - | - | - | downloads77-windows.napps-1.com (65707), spclient.wg.spotify.com (53002), gue1-spclient.sp | - | - | - | - | - | - |
| 192.168.1.252 | `4c:e6:76:22:8c:58` | BUFFALO.INC | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |
| 192.168.1.253 | `ac:f1:df:0a:7e:d2` | D-Link International | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |

## 192.168.4.x — 52 devices, 41 without a real name, 0 proposed by HAL

| IP | MAC | Vendor | State | Current name | HAL integration | HAL device | HAL area | DNS top domains | **proposed name** | type | location | group | confidence | conflict |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 192.168.4.1 | `28:ec:22:db:be:92` | eero inc. | placeholder | (name not found) | - | - | - | edge.e2ro.com (14275), eeroup.com (13605), cloudfront.eeroupdate.com (9965) | - | - | - | - | - | - |
| 192.168.4.10 | `e0:d4:e8:95:1c:26` | Intel Corporate | named | monolith.tt.omp | - | - | - | otel.cline.bot (292554), cartman.jottacloud.com (229628), api.godaddy.com (127538) | - | - | - | - | - | - |
| 192.168.4.20 | `52:9c:46:9f:92:5b` | (Unknown: locally administ | placeholder | (name not found) | - | - | - | fw-eventstream.prod.gws.ring.amazon.dev (13426), 2.pool.ntp.org (1405), ch.devices.prod.rs | - | - | - | - | - | - |
| 192.168.4.21 | `2c:bc:bb:29:b7:d8` | Espressif Inc. | placeholder | (name not found) | - | - | - | scs.samsungqbe.com (105290), browser-intake-datadoghq.com (18835), lcprd1.samsungcloudsolu | - | - | - | - | - | - |
| 192.168.4.22 | `10:2c:6b:57:54:08` | AMPAK Technology, Inc. | placeholder | (name not found) | - | - | - | m2.tuyaus.com (418), trouter-us.production.nest.com (287), trouter.weave-us-east1.producti | - | - | - | - | - | - |
| 192.168.4.26 | `fc:65:de:ea:dd:d7` | Amazon Technologies Inc. | placeholder | (name not found) | - | - | - | api.amazonalexa.com (9747), d3p8zr0ffa9t17.cloudfront.net (8724), web.diagnostic.networkin | - | - | - | - | - | - |
| 192.168.4.27 | `d4:8d:26:27:f0:54` | LG Innotek | placeholder | (name not found) | - | - | - | common.iot.aic.lgthinq.com (1921), aic-mclip.lgthinq.com (1531), trouter-us.production.nes | - | - | - | - | - | - |
| 192.168.4.28 | `66:24:35:81:47:5f` | (Unknown: locally administ | named | HPFC3FDB1BD75D | - | - | - | ccp-lh.googleusercontent.com (59252), clients3.google.com (22098), play.googleapis.com (20 | - | - | - | - | - | - |
| 192.168.4.31 | `cc:a7:c1:59:98:cb` | Google, Inc. | placeholder | (name not found) | - | - | - | ccp-lh.googleusercontent.com (57425), clients3.google.com (21319), clients4.google.com (17 | - | - | - | - | - | - |
| 192.168.4.32 | `cc:a7:c1:60:5b:b9` | Google, Inc. | placeholder | (name not found) | - | - | - | www.googleapis.com (1222), trouter-us.production.nest.com (1031), www.googleadservices.com | - | - | - | - | - | - |
| 192.168.4.34 | `2c:d0:5a:f3:00:f1` | Liteon Technology Corporat | named | ACER_W700 | - | - | - | ccp-lh.googleusercontent.com (57106), clients3.google.com (20795), play.googleapis.com (19 | - | - | - | - | - | - |
| 192.168.4.37 | `fc:3f:db:1b:d7:5d` | Hewlett Packard | named | HPFC3FDB1BD75D | - | - | - | google.com (9501), www.google.com (2262), opcode (2030) | - | - | - | - | - | - |
| 192.168.4.38 | `68:72:c3:03:c0:72` | Samsung Electronics Co.,Lt | placeholder | (name not found) | - | - | - | scs.samsungqbe.com (216418), s192-168-4-63.efc5d91c9e6c4c02ad2baf3f1bd5b218.plex.direct (6 | - | - | - | - | - | - |
| 192.168.4.39 | `4e:a3:54:ba:cc:1f` | (Unknown: locally administ | placeholder | (name not found) | - | - | - | prod.gluroo.com (15440), mask.icloud.com (14345), gateway.fe2.apple-dns.net (10880) | - | - | - | - | - | - |
| 192.168.4.41 | `b0:ce:18:26:f6:9e` | Zhejiang shenghui lighting | user | Element.Wi-Fi.Hub | - | - | - | us-elements.cloud.sengled.com (3126916) | - | - | - | - | - | - |
| 192.168.4.46 | `f8:b1:56:fe:96:bb` | Dell Inc. | named | SDOW | - | - | - | downloads77-windows.x9fnzrtl4x8pynsf.com (2090), 427a67.rufio.hls.live-video.net (1195), u | - | - | - | - | - | - |
| 192.168.4.48 | `74:d6:37:57:11:f2` | Amazon Technologies Inc. | placeholder | (name not found) | - | - | - | api.amazonalexa.com (32396), 20c21bbc399f9ef2c91f0365d42531bf5023b70d32dbaf7f53f0b49d5110f | - | - | - | - | - | - |
| 192.168.4.50 | `e0:4f:43:98:ef:b6` | Universal Global Scientifi | placeholder | (name not found) | - | - | - | globalproxy.ad.cibc.com (5814), p-hsjjeaeij543k.ad.cibc.com (3524), globalproxy.cibc.com ( | - | - | - | - | - | - |
| 192.168.4.52 | `d4:ad:fc:e3:87:34` | Shenzhen Intellirocks Tech | placeholder | (name not found) | - | - | - | aqm3wd1qlc3dy-ats.iot.us-east-1.amazonaws.com (1218), gspe1-ssl.ls.apple.com (6), configur | - | - | - | - | - | - |
| 192.168.4.53 | `f0:f0:a4:f0:5f:e7` | Amazon Technologies Inc. | placeholder | (name not found) | - | - | - | web.diagnostic.networking.aws.dev (41932), api.amazonalexa.com (16211), https.web.diagnost | - | - | - | - | - | - |
| 192.168.4.56 | `00:f6:20:77:ff:6f` | Google, Inc. | placeholder | (name not found) | - | - | - | www.youtube.com (1359), www.google.com (228), mtalk.google.com (201) | - | - | - | - | - | - |
| 192.168.4.63 | `84:47:09:23:43:87` | Shenzhen IP3 Century Intel | named | BOSGAME | - | - | - | downloads77-windows.napps-1.com (127217), spclient.wg.spotify.com (53416), gue1-spclient.s | - | - | - | - | - | - |
| 192.168.4.72 | `42:aa:e5:b5:ab:f5` | (Unknown: locally administ | placeholder | (name not found) | - | - | - | www.google.com (154), z-m-gateway.facebook.com (69), gue1-spclient.spotify.com (55) | - | - | - | - | - | - |
| 192.168.4.82 | `24:18:c6:16:08:3a` | HUNAN FN-LINK TECHNOLOGY L | named | dreame_vacuum_p2029.kea.tt.omp | - | - | - | 10000.mt.us.iot.dreame.tech (2640), dreame-us.iot.dreame.tech (1910), dreame-us.oss-us-wes | - | - | - | - | - | - |
| 192.168.4.84 | `84:f3:eb:67:d4:0d` | Espressif Inc. | placeholder | (name not found) | - | - | - | m2.tuyaus.com (529), a3.tuyaus.com (39), www.google.com (1) | - | - | - | - | - | - |
| 192.168.4.85 | `08:00:27:fd:ad:5c` | PCS Systemtechnik GmbH | placeholder | (name not found) | - | - | - | checkonline.home-assistant.io (25984), . (1410), us.iot.dreame.tech (642) | - | - | - | - | - | - |
| 192.168.4.87 | `ac:9f:c3:69:9a:1e` | Ring LLC | placeholder | (name not found) | - | - | - | fw-eventstream.prod.gws.ring.amazon.dev (29870), clownfish.devices.prod.rss.ring.amazon.de | - | - | - | - | - | - |
| 192.168.4.88 | `5c:47:5e:92:05:02` | Ring LLC | placeholder | (name not found) | - | - | - | fw-eventstream.prod.gws.ring.amazon.dev (28900), 2.pool.ntp.org (2965), ch.devices.prod.rs | - | - | - | - | - | - |
| 192.168.4.90 | `d4:be:d9:a5:ae:ae` | Dell Inc. | named | TTDI3-U24-S2501 | - | - | - | livepatch.canonical.com (222), cdn.fwupd.org (110), ca.archive.ubuntu.com (86) | - | - | - | - | - | - |
| 192.168.4.94 | `22:d5:1b:fd:f1:9d` | (Unknown: locally administ | placeholder | (name not found) | - | - | - | updates.cdn-apple.com (8), updates.g.aaplimg.com (4), us-north-courier-vs.push-apple.com.a | - | - | - | - | - | - |
| 192.168.4.100 | `1a:0e:13:25:97:4f` | (Unknown: locally administ | placeholder | (name not found) | - | - | - | d3p8zr0ffa9t17.cloudfront.net (17980), web.diagnostic.networking.aws.dev (14366), api.amaz | - | - | - | - | - | - |
| 192.168.4.100 | `28:73:f6:1e:8c:98` | Amazon Technologies Inc. | named | HPFC3FDB1BD75D (IP match) | - | - | - | d3p8zr0ffa9t17.cloudfront.net (17980), web.diagnostic.networking.aws.dev (14366), api.amaz | - | - | - | - | - | - |
| 192.168.4.101 | `dc:56:7b:80:20:91` | CLOUD NETWORK TECHNOLOGY S | placeholder | (name not found) | - | - | - | alerts6.envisacor.com (24131), garmin.com (8), esdk-ffl.spotify.com (4) | - | - | - | - | - | - |
| 192.168.4.102 | `a0:28:84:40:01:5b` | Garmin International | placeholder | (name not found) | - | - | - | scribe.logs.roku.com (12089), liberty.logs.roku.com (5475), mask.icloud.com (3675) | - | - | - | - | - | - |
| 192.168.4.102 | `a8:a6:48:dc:cf:f3` | Qingdao Hisense Communicat | placeholder | (name not found) | - | - | - | scribe.logs.roku.com (12089), liberty.logs.roku.com (5475), mask.icloud.com (3675) | - | - | - | - | - | - |
| 192.168.4.110 | `cc:9e:a2:f8:12:66` | Amazon Technologies Inc. | placeholder | (name not found) | - | - | - | web.diagnostic.networking.aws.dev (14516), api.amazonalexa.com (5622), acsechocaptiveporta | - | - | - | - | - | - |
| 192.168.4.112 | `9e:33:5f:bc:78:04` | (Unknown: locally administ | placeholder | (name not found) | - | - | - | www.google.com (7245), play.googleapis.com (40), proxy4.fongo.com (39) | - | - | - | - | - | - |
| 192.168.4.113 | `48:e1:e9:ca:18:7f` | Chengdu Meross Technology  | placeholder | (name not found) | - | - | - | mqtt-us-4.meross.com (524), 2.north-america.pool.ntp.org (402), 0.north-america.pool.ntp.o | - | - | - | - | - | - |
| 192.168.4.114 | `1c:53:f9:12:72:58` | Google, Inc. | named | ACER_W700 (IP match) | - | - | - | ccp-lh.googleusercontent.com (61180), clients3.google.com (22925), play.googleapis.com (21 | - | - | - | - | - | - |
| 192.168.4.115 | `ac:67:84:8f:3a:0f` | Google, Inc. | placeholder | (name not found) | - | - | - | ccp-lh.googleusercontent.com (57300), clients3.google.com (22136), clients4.google.com (17 | - | - | - | - | - | - |
| 192.168.4.117 | `cc:a7:c1:60:7b:45` | Google, Inc. | placeholder | (name not found) | - | - | - | trouter-us.production.nest.com (783), trouter.weave-us-east1.production.nest.com (37), 186 | - | - | - | - | - | - |
| 192.168.4.120 | `36:b4:14:d0:d4:4d` | (Unknown: locally administ | placeholder | (name not found) | - | - | - | us-north-courier-vs.push-apple.com.akadns.net (50), gateway.icloud.com (15), api.smoot.app | - | - | - | - | - | - |
| 192.168.4.121 | `0a:f3:99:ba:b1:e3` | (Unknown: locally administ | placeholder | (name not found) | - | - | - | settings-win.data.microsoft.com (79), xsts.auth.xboxlive.com (30), update.xboxlive.com (27 | - | - | - | - | - | - |
| 192.168.4.122 | `0e:8c:6c:6f:cd:c4` | (Unknown: locally administ | placeholder | (name not found) | - | - | - | settings-win.data.microsoft.com (86), xsts.auth.xboxlive.com (42), updates.cdn-apple.com ( | - | - | - | - | - | - |
| 192.168.4.123 | `f8:28:19:fb:f5:f7` | Liteon Technology Corporat | placeholder | (name not found) | - | - | - | scribe.logs.roku.com (498), v20.events.data.microsoft.com (294), liberty.logs.roku.com (28 | - | - | - | - | - | - |
| 192.168.4.124 | `00:1c:2a:04:24:1e` | Envisacor Technologies Inc | placeholder | (name not found) | - | - | - | alerts6.envisacor.com (556), www.google.com (1) | - | - | - | - | - | - |
| 192.168.4.125 | `fc:49:2d:a9:5d:3d` | Amazon Technologies Inc. | placeholder | (name not found) | - | - | - | web.diagnostic.networking.aws.dev (561), acsechocaptiveportal.com (350), api.amazonalexa.c | - | - | - | - | - | - |
| 192.168.4.126 | `e0:46:9a:24:c7:32` | NETGEAR | placeholder | (name not found) | - | - | - | m3-us.lifeaiot.com (390), h3-az.iot-dns.com (297), 10000.mt.us.iot.dreame.tech (260) | - | - | - | - | - | - |
| 192.168.4.128 | `08:9e:01:59:c4:73` | Quanta Computer Inc. | placeholder | (name not found) | - | - | - | www.googleapis.com (48), android.googleapis.com (41), android.clients.google.com (35) | - | - | - | - | - | - |
| 192.168.4.129 | `04:27:28:af:81:f5` | Microsoft Corporation | placeholder | (name not found) | - | - | - | settings-win.data.microsoft.com (25), xsts.auth.xboxlive.com (10), update.xboxlive.com (7) | - | - | - | - | - | - |
| 192.168.4.251 | `50:d4:f7:24:c4:9c` | TP-LINK TECHNOLOGIES CO.,L | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |
| 192.168.4.252 | `98:da:c4:a4:4c:4a` | TP-LINK TECHNOLOGIES CO.,L | placeholder | (name not found) | - | - | - | - | - | - | - | - | - | - |

