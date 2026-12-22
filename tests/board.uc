// Minimal replacements for hardware and procd in the Docker test fixture.
import * as loop from 'uloop';
import {connect} from 'ubus';
loop.init();
let conn=connect();
let board=conn.publish('system',{board:{call:function(req){
 req.reply({hostname:'OpenWrt-test',release:{description:'OpenWrt 25.12.6'}});
}}});
let svc=conn.publish('service',{list:{args:{name:'test'},call:function(req){
 req.reply({transmission:{instances:{main:{running:true}}}});
}}});
loop.run();
