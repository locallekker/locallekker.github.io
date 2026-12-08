import test from "node:test"
import assert from "node:assert/strict"
import {processProviderCancellation} from "./provider-cancellations.ts"

const request={member_id:"fixture",email:"member@example.invalid",customer_code:null,
  subscription_codes:["SUB_saved"],claim_token:"fixture-token"}
function fixture() {
  const disabled=[],finished=[]
  const store={async assertUnsharedCustomer(){},async finish(r,error){finished.push(error)}}
  const provider={
    async cancellationInventory(){return {customerCode:"CUS_fixture",codes:["SUB_discovered","SUB_saved"],
      renewingCodes:disabled.length?[]:["SUB_discovered","SUB_saved"]}},
    async disableSubscription(code,customer){assert.equal(customer,"CUS_fixture");disabled.push(code)},
  }
  return {disabled,finished,store,provider}
}
test("cancellation discovers all plans even without a saved customer or subscription link",async ()=>{
  const f=fixture()
  assert.equal(await processProviderCancellation(f.store,f.provider,{...request,subscription_codes:[]}),"complete")
  assert.deepEqual(f.disabled,["SUB_discovered","SUB_saved"])
  assert.deepEqual(f.finished,[null])
})
test("cancellation remains durable and pending for discovery failure or shared identities",async ()=>{
  for(const stage of ["discovery","identity"]){
    const f=fixture()
    if(stage==="discovery") f.provider.cancellationInventory=async()=>{throw Error("inventory unavailable")}
    else f.store.assertUnsharedCustomer=async()=>{throw Error("shared identity")}
    assert.equal(await processProviderCancellation(f.store,f.provider,request),"pending")
    assert.equal(f.disabled.length,0);assert.equal(f.finished.length,1);assert(f.finished[0])
  }
})
test("partial provider failure does not complete cancellation and is safe to retry",async ()=>{
  const f=fixture()
  f.provider.disableSubscription=async code=>{f.disabled.push(code);if(code==="SUB_saved")throw Error("provider unavailable")}
  assert.equal(await processProviderCancellation(f.store,f.provider,request),"pending")
  assert.deepEqual(f.disabled,["SUB_discovered","SUB_saved"]);assert(f.finished[0])
})
test("remaining or newly discovered renewing plans prevent completion",async ()=>{
  const f=fixture()
  f.provider.cancellationInventory=async()=>({customerCode:"CUS_fixture",codes:["SUB_discovered"],
    renewingCodes:["SUB_discovered"]})
  assert.equal(await processProviderCancellation(f.store,f.provider,request),"pending")
  assert(f.finished[0])
})
test("a lost completion claim surfaces an error instead of success",async ()=>{
  const f=fixture()
  f.store.finish=async()=>{throw Error("claim changed")}
  await assert.rejects(processProviderCancellation(f.store,f.provider,request),/claim changed/)
})
