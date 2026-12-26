#!/usr/bin/env node
// Local JSON-RPC fixture. No account, network connection or actual inference.
const readline=require("node:readline"),crypto=require("node:crypto")
if(process.argv.includes('--version')){console.log('codex-cli 0.200.0');process.exit()}
if(!process.argv.includes('app-server'))process.exit()
const send=x=>console.log(JSON.stringify(x))
const thread={sessionId:crypto.randomUUID(),projectId:null,id:crypto.randomUUID(),preview:"test",ephemeral:true,modelProvider:'openai',createdAt:Math.floor(Date.now()/1000),updatedAt:Math.floor(Date.now()/1000),status:{type:'idle'},path:null,cwd:process.cwd(),cliVersion:'0.200.0',source:'appServer',gitInfo:null,name:null,turns:[]}
const model='gpt-5.4'
readline.createInterface({input:process.stdin}).on('line',line=>{
 const q=JSON.parse(line);if(!q.method || q.id===undefined)return;
 let result={}
 switch(q.method){
 case 'initialize':result={userAgent:'codex-cli/0.200.0',codexHome:process.env.CODEX_HOME||__dirname,platformFamily:'unix',platformOs:'macos'};break
 case 'account/read': result={account:{type:"apiKey"},requiresOpenaiAuth:false};break
 case 'account/rateLimits/read':result={rateLimits:{primary:null,secondary:null,credits:null,planType:null}};break
 case 'model/list':result={data:[{id:model,model,displayName:model,description:'fixture',supportedReasoningEfforts:[{reasoningEffort:'medium',description:'medium'}],defaultReasoningEffort:'medium',isDefault:true,hidden:false,inputModalities:['text'],supportsPersonality:false}],nextCursor:null};break
 case 'config/read':result={config:{},origins:{},layers:[]};break
 case 'thread/start':case 'thread/resume':
 thread.id=q.params.threadId||thread.id;result={thread,model,modelProvider:'openai',cwd:thread.cwd,approvalsReviewer:'user',approvalPolicy:'never',sandbox:{type:'dangerFullAccess'},reasoningEffort:null};break
 case 'turn/start':{
 const turn={id:crypto.randomUUID(),status:'inProgress',items:[],error:null},item={id:crypto.randomUUID(),type:'agentMessage',text:'OK',phase:'final_answer'}
 const tid=q.params.threadId
 const event=(method,data)=>send({method,params:{threadId:tid,...data}})
 const wantPause=JSON.stringify(q.params.input).includes('need-approval')
 const wait=wantPause?2600:0
 result={turn}
 setTimeout(()=>event('turn/started',{turn}),50)
 if(wantPause)setTimeout(()=>send({id:500,method:'item/tool/requestUserInput',params:{threadId:tid,turnId:turn.id,isBlocking:true,itemId:crypto.randomUUID(),questions:[{id:'confirm',header:'Approve',question:'Test?',isOther:false,isSecret:false,options:[{label:'Yes',description:'A'},{label:'No',description:'B'}]}]}}),500)
 setTimeout(()=>event('item/started',{turnId:turn.id,item:{...item,text:''}}),650+wait)
 setTimeout(()=>event('item/completed',{turnId:turn.id,item}),950+wait)
 setTimeout(()=>{event('turn/completed',{turn:{...turn,items:[item],status:'completed'}})},1800+wait)
 break}
 default:result={data:[],nextCursor:null}
 }
 if(q.method)send({id:q.id,result})
})
