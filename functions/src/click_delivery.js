'use strict';
const {vendorRequest}=require('./delivery');
const {classifyClickResponse}=require('./click_response');
const CLICK_PROVIDER='click_delivery_v1';
const CLICK_BASE='https://admin.clickdelivery.org/Client';
// Observed live on 2026-10-19: Click stored only the first 25 characters of the
// supplied Client_Serial. This local limit mirrors that provider behaviour; it
// is not a documented field constraint.
const CLICK_CLIENT_SERIAL_MAX=25;
// The provider's setorder field list, exactly as supplied. No extra field is
// added by the builder. The confirmed production send path is sendClickOrder
// below, gated by clickSendEnabled and the server-side company allowlist.
const CLICK_SETORDER_FIELDS=Object.freeze(['User_Name','User_Pass','Client_Serial','Reciver_Name','Reciver_Phone','Reciver_Address','Ord_Content','Ord_Quantity','Ord_Amt','Ord_Note','Is_Ord_Exchange','Open_Shippment']);
// Request-only evidence: collection /item/0/request. No response schema supplied.
function getOrderBody(orderId,credentials) {
  // A deliberately narrow local subset of the numeric example, not a claim
  // that Click has documented its complete ID range/type constraints.
  if(!Number.isSafeInteger(orderId)||orderId<1)throw Error('invalid_click_order_id');
  if(!credentials||!['User_Name','User_Pass'].every(k=>typeof credentials[k]==='string'&&credentials[k].length>0&&credentials[k].length<=2000))throw Error('invalid_click_credentials');
  return {Order_ID:orderId,User_Name:credentials.User_Name,User_Pass:credentials.User_Pass};
}
// Verified live on 2026-10-19: getorder accepts the exact 25-character
// Client_Serial as Order_ID plus the client code as User_ID. The policy number
// (1318368) is not accepted in this field.
function getOrderBodyByUserId(orderRef,clientCode) {
  const ref=typeof orderRef==='string'?orderRef.trim():'';
  if(!ref||ref.length>CLICK_CLIENT_SERIAL_MAX)throw Error('invalid_click_order_ref');
  const userId=Number(clientCode);
  if(!Number.isSafeInteger(userId)||userId<1)throw Error('invalid_click_user_id');
  return {Order_ID:ref,User_ID:userId};
}
const CLICK_AMBIGUOUS_CREATE_MESSAGE="The cast to value type 'System.Int64' failed";
// The value sent as Click's `Client_Serial` — the field Click's own portal
// labels «كود التاجر» (English: Reference no). Velnix fills it with the
// sequential order number (e.g. `VNX-000001`): it is unique per shipment, it is
// short enough that Click never truncates it (its 25-character storage limit is
// documented in CLICK_CLIENT_SERIAL_MAX), so the code stored at Click always
// equals the one Velnix displays. It must not be derived from the Firestore
// document id and must not be confused with the Click User_ID/client code
// (number 1603), which lives in the company settings. A caller that supplies
// its own `clientSerial` still wins.
function clickClientSerial(value,orderNumber,orderId){
  const supplied=typeof value==='string'&&value.trim()?value.trim():'';
  const sequence=typeof orderNumber==='string'&&orderNumber.trim()?orderNumber.trim():'';
  const raw=supplied||sequence||`VNX-${orderId}`;
  // Click stores only 25 characters. Silently truncating can merge two
  // different references, so an overlong value is refused.
  if(raw.length>CLICK_CLIENT_SERIAL_MAX)throw Error('invalid_click_client_serial');
  return raw;
}
function clickText(value,max,error){
  const out=typeof value==='string'?value.trim():'';
  if(!out||out.length>max)throw Error(error);
  return out;
}
function clickPhone(value){
  const digits=String(value??'').replace(/\D/g,'');
  if(!/^[0-9]{9,15}$/.test(digits))throw Error('invalid_click_receiver_phone');
  return digits;
}
function clickAmount(amountMinor){
  if(!Number.isSafeInteger(amountMinor)||amountMinor<0)throw Error('invalid_click_amount');
  // Velnix stores JOD in fils. Send a clean 3-decimal JOD number; no fees are
  // added or subtracted here.
  return Number((amountMinor/1000).toFixed(3));
}
// Builder for the confirmed production setorder payload. The caller classifies
// the response from its actual content and verifies every unconfirmed outcome
// with a read-only getorder before asking a human to review.
function setOrderBody(order,credentials) {
  if(!order||typeof order!=='object'||Array.isArray(order))throw Error('invalid_click_order');
  if(!credentials||typeof credentials!=='object'||Array.isArray(credentials)||typeof credentials.User_Name!=='string'||typeof credentials.User_Pass!=='string'||!credentials.User_Name||!credentials.User_Pass)throw Error('invalid_click_credentials');
  const quantity=Number(order.quantity);
  if(!Number.isSafeInteger(quantity)||quantity<1||quantity>10000)throw Error('invalid_click_quantity');
  const amountMinor=Number(order.amountMinor);
  if(!Number.isSafeInteger(amountMinor)||amountMinor<0)throw Error('invalid_click_amount');
  const address=[order.city,order.area,order.address].map(v=>typeof v==='string'?v.trim():'').filter(Boolean).join(' - ');
  if(!address)throw Error('invalid_click_receiver_address');
  return {
    User_Name:credentials.User_Name,
    User_Pass:credentials.User_Pass,
    Client_Serial:clickClientSerial(order.clientSerial,order.orderNumber,order.id),
    Reciver_Name:clickText(order.customer,120,'invalid_click_receiver_name'),
    Reciver_Phone:clickPhone(order.phone),
    Reciver_Address:address,
    Ord_Content:clickText(order.description,500,'invalid_click_content'),
    Ord_Quantity:quantity,
    // Owner-approved operational mapping: Velnix order amount -> Click Ord_Amt.
    // No fees, discounts or settlement values are added by Velnix.
    Ord_Amt:clickAmount(amountMinor),
    Ord_Note:typeof order.note==='string'?order.note.trim().slice(0,600):'',
    Is_Ord_Exchange:order.isOrderExchange===true,
    Open_Shippment:order.openShipment===true,
  };
}
// Classifies a setorder response from the evidence actually present. Rules:
//  - 401/credential errors are a definite authentication rejection;
//  - a definite validation/application rejection is a failure (no creation);
//  - a 5xx, 408/429 or transport-level failure is UNKNOWN (the request may have
//    been applied before the error);
//  - a 2xx is only a confirmed creation when the response carries a positive
//    numeric Order_ID. A 2xx without that evidence stays ambiguous;
//  - the observed .NET Int64 HTTP 400 is ambiguous: it is proven to have
//    created a shipment on 2026-10-19.
// No branch invents a success body the provider never documented.
function classifySetOrderResponse(status,json){
  const base=classifyClickResponse(status,json);
  if(base.kind==='authentication_required')return {kind:'auth_required',message:base.message};
  // A server-side or throttling failure may happen after Click committed the
  // shipment. It is UNKNOWN even when the body looks like an application error.
  if(status===408||status===425||status===429||status>=500)return {kind:'ambiguous_creation',message:base.message||null};
  if(base.kind==='application_error'){
    if(typeof base.message==='string'&&base.message.includes(CLICK_AMBIGUOUS_CREATE_MESSAGE))return {kind:'ambiguous_creation',message:base.message};
    return {kind:'rejected',message:base.message};
  }
  if(base.kind==='framework_error'){
    // A framework error on a 2xx is still an unrecognised body, not a success.
    return status>=200&&status<300?{kind:'ambiguous_creation',message:base.message}:{kind:'rejected',message:base.message};
  }
  if(Number.isInteger(status)&&status>=200&&status<300){
    const orderId=clickOrderIdFromSetOrderResponse(json);
    if(orderId!==null)return {kind:'created',orderId,message:null};
    return {kind:'ambiguous_creation',message:null};
  }
  return {kind:'rejected',message:base.message};
}
function isAmbiguousSetOrderOutcome(status,json){
  return classifySetOrderResponse(status,json).kind==='ambiguous_creation';
}
// Order_ID is the only documented identifier name. Other names are not guessed.
function clickOrderIdFromSetOrderResponse(json){
  if(!json||typeof json!=='object'||Array.isArray(json))return null;
  const value=json.Order_ID;
  return Number.isSafeInteger(value)&&value>0?value:null;
}
function assertClickUrl(company){
  let url;try{url=new URL(company.apiUrl);}catch(_){throw Error('invalid_click_url');}
  if(url.href.replace(/\/$/,'')!==CLICK_BASE)throw Error('invalid_click_url');
}
const blocked=()=>{throw Error('click_contract_incomplete');};
// Direct adapter methods stay quarantined so no caller can create, poll or
// invent a /health endpoint outside the gated send/reconcile paths below.
const clickDelivery=Object.freeze({health:blocked,create:blocked,status:blocked});
async function exerciseGetOrderRequest(company,credentials,orderId,transport){
  if(typeof transport!=='function')throw Error('click_live_calls_disabled');
  assertClickUrl(company);
  await vendorRequest({...company,provider:CLICK_PROVIDER},null,'POST','/getorder',getOrderBody(orderId,credentials),transport);
  // HTTP 200 and an object are not evidence of business success. Discard the
  // unverified response: no IDs/statuses/amounts are guessed or persisted.
  throw Error('click_response_contract_incomplete');
}
// The verified read-only Click contract. This function never creates, removes
// or modifies a shipment.
async function readClickOrder(company,orderRef,userId,transport=fetch,{timeoutMs=12000}={}){
  assertClickUrl(company);
  const body=getOrderBodyByUserId(orderRef,userId);
  if(typeof transport!=='function')throw Error('click_transport_unavailable');
  const budget=Number.isFinite(timeoutMs)&&timeoutMs>0&&timeoutMs<=30000?timeoutMs:12000;
  const control=new AbortController(),timer=setTimeout(()=>control.abort(),budget);
  try {
    const response=await transport(CLICK_BASE+'/getorder',{method:'POST',redirect:'error',signal:control.signal,
      headers:{Authorization:'client','Content-Type':'application/json',Accept:'application/json'},body:JSON.stringify(body)});
    const buffer=Buffer.from(await response.arrayBuffer());
    if(buffer.length>1024*1024)throw Error('click_response_too_large');
    let json;try{json=JSON.parse(buffer.toString('utf8'));}catch(_){throw Error('click_invalid_json');}
    return {status:response.status,json};
  } finally {clearTimeout(timer);}
}
// Production send path, gated by the company's server-side clickSendEnabled
// flag. Returns a confirmed creation only when Click returned a positive
// Order_ID. All other outcomes are classified, never assumed: the caller can
// then verify with a read-only getorder before asking a human to review.
async function sendClickOrder(company,order,credentials,transport=fetch){
  if(!company||company.clickSendEnabled!==true)throw Error('click_send_disabled');
  assertClickUrl(company);
  const body=setOrderBody(order,credentials);
  if(typeof transport!=='function')throw Error('click_transport_unavailable');
  const control=new AbortController(),timer=setTimeout(()=>control.abort(),15000);
  let response,buffer;
  try {
    response=await transport(CLICK_BASE+'/setorder',{method:'POST',redirect:'error',signal:control.signal,
      headers:{Authorization:'client','Content-Type':'application/json',Accept:'application/json'},body:JSON.stringify(body)});
    buffer=Buffer.from(await response.arrayBuffer());
  } finally {clearTimeout(timer);}
  if(buffer.length>1024*1024)throw Error('click_response_too_large');
  let json=null;try{json=JSON.parse(buffer.toString('utf8'));}catch(_){json=null;}
  const result=classifySetOrderResponse(response.status,json);
  if(result.kind==='auth_required'){const e=new Error('click_auth_failed');e.code='click_auth_failed';e.httpStatus=response.status;throw e;}
  if(result.kind==='created'){
    // Client_Serial (the «كود التاجر» field) is the value actually sent, so what
    // Velnix stores always matches what Click stored.
    return {ok:true,clickOrderId:result.orderId,clickOrderRef:body.Client_Serial,
      clickClientSerial:body.Client_Serial};
  }
  if(result.kind==='ambiguous_creation'){
    const e=new Error('click_ambiguous_creation');e.code='click_ambiguous_creation';e.httpStatus=response.status;
    e.clickOrderRef=body.Client_Serial;
    e.clickClientSerial=body.Client_Serial;
    throw e;
  }
  const e=new Error('click_send_rejected');e.code='click_send_rejected';e.httpStatus=response.status;e.vendorMessage=result.message||null;throw e;
}
module.exports={CLICK_PROVIDER,CLICK_BASE,CLICK_CLIENT_SERIAL_MAX,CLICK_SETORDER_FIELDS,assertClickUrl,getOrderBody,getOrderBodyByUserId,clickClientSerial,setOrderBody,classifySetOrderResponse,isAmbiguousSetOrderOutcome,clickOrderIdFromSetOrderResponse,exerciseGetOrderRequest,readClickOrder,sendClickOrder,clickDelivery};
