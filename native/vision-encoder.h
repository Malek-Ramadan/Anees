#pragma once
#include "runtime.h"
#import <Accelerate/Accelerate.h>
#include <functional>

// Native Qwen4-35B-A3B Q8_0 visual transformer. The file is read only while
// processing media, before loading the language model. Expand one projection
// at a time for the Apple matrix units and keep the 2048-wide outputs.
namespace q4 {
class VisionEncoder {
    static constexpr int dim=1152, heads=16, head=72, wide=4304;
    static constexpr size_t header=19680;
    using Vec=std::vector<float>;
    Mapping map;
    struct W {const unsigned char *p; unsigned type; size_t count;};
    std::unordered_map<string,W> params;
    Vec matrix;
    const W &weight(const string &name,size_t count) const {
        auto &w=params.at(name);
        if(w.count!=count) throw runtime_error("Unexpected vision tensor shape.");
        return w;
    }
    const float *floats(const string &name,size_t n) const {
        auto &w=weight(name,n);
        if(w.type!=0) throw runtime_error("Invalid vision vector.");
        return reinterpret_cast<const float *>(w.p);
    }
    const float *expand(const string &name,size_t n){
        auto &w=weight(name,n);
        if(!w.type) return floats(name,n);
        matrix.resize(n);
        float *out=matrix.data();
        if(w.type==1){
            auto *h=reinterpret_cast<const __fp16 *>(w.p);
            for(size_t i=0;i<n;i++) out[i]=float(h[i]);
        }else if(w.type==8 && n%32==0){
            const auto *p=w.p;
            for(size_t i=0;i<n;i+=32,p+=34){
                __fp16 scale;
                memcpy(&scale,p,2);
                float d=scale;
                for(int j=0;j<32;j++) out[i+j]=d*int8_t(p[2+j]);
            }
        }else throw runtime_error("Unsupported vision quantization.");
        return out;
    }
    static void mul(const float *x,const float *w,float *out,int rows,int input,int output,float beta=0){
        cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasTrans,rows,output,input,1,x,input,w,input,beta,out,output);
    }
    void linear(const string &name,const Vec &x,Vec &out,int n,int in,int width,bool add=false){
        out.resize(n*width);
        mul(x.data(),expand(name+".weight",in*width),out.data(),n,in,width,add?1:0);
        const float *bias=floats(name+".bias",width);
        for(int i=0;i<n;i++) for(int j=0;j<width;j++) out[i*width+j]+=bias[j];
    }
    void norm(const string &name,const Vec &x,Vec &out,int n) const {
        const float *w=floats(name+".weight",dim),*b=floats(name+".bias",dim);
        out.resize(n*dim);
        for(int i=0;i<n;i++){
            auto v=x.data()+i*dim;
            float avg,ss;
            vDSP_meanv(v,1,&avg,dim);
            auto a=out.data()+i*dim;
            for(int j=0;j<dim;j++) a[j]=v[j]-avg;
            vDSP_svesq(a,1,&ss,dim);
            float inv=1/sqrtf(ss/dim+1e-6f);
            for(int j=0;j<dim;j++) a[j]=a[j]*inv*w[j]+b[j];
        }
    }
    static void gelu(Vec &x){
        float temp[2048];
        for(size_t base=0;base<x.size();base+=2048){
            int n=std::min<size_t>(2048,x.size()-base);
            float *p=x.data()+base;
            for(int j=0;j<n;j++) temp[j]=.7978845608f*p[j]*(1+.044715f*p[j]*p[j]);
            vvtanhf(temp,temp,&n);
            for(int j=0;j<n;j++) p[j]*=.5f*(1+temp[j]);
        }
    }
    static void attend(Vec &qkv,Vec &out,const Vec &trig,int n){
        // Per-patch 2D RoPE. The first 18 pairs encode height and the
        // remaining 18 encode width, with independent frequency schedules.
        for(int i=0;i<n;i++) for(int a=0;a<2*heads;a++){
            auto p=qkv.data()+i*3*dim+a*head;
            auto t=trig.data()+i*head;
            for(int j=0;j<head/2;j++){
                float u=p[j],v=p[j+36];
                p[j]=u*t[j]-v*t[j+36];
                p[j+36]=v*t[j]+u*t[j+36];
            }
        }
        out.resize(n*dim);
        Vec score(n*n);
        for(int h=0;h<heads;h++){
            auto q=qkv.data()+h*head;
            cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasTrans,n,n,head,1/sqrtf(head),q,3*dim,
                        q+dim,3*dim,0,score.data(),n);
            for(int i=0;i<n;i++){
                auto row=score.data()+i*n;
                float peak,sum;
                vDSP_maxv(row,1,&peak,n);
                for(int j=0;j<n;j++) row[j]-=peak;
                vvexpf(row,row,&n);
                vDSP_sve(row,1,&sum,n);
                float inverse=1/sum;
                vDSP_vsmul(row,1,&inverse,row,1,n);
            }
            cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasNoTrans,n,head,n,1,score.data(),n,q+2*dim,
                        3*dim,0,out.data()+h*head,dim);
        }
    }
public:
    VisionEncoder(){
        map.openFile("models/mmproj-Qwen4-35B-A3B-Q8_0.gguf",614194208);
        map.verify(0,header,"05031fe5c07d3d0579b4e84c4e0ecc54490730c710faef045f0ab6e17766be6e");
        // This exact verified GGUF header contains 334 tensor descriptors
        // beginning at byte 1200, with offsets relative to the aligned payload.
        auto base=static_cast<const unsigned char *>(map.base);
        auto cur=base+1200;
        auto get=[&](size_t n){uint64_t v=0; memcpy(&v,cur,n); cur+=n; return v;};
        for(unsigned i=0;i<334;i++){
            auto length=get(8);
            string key((const char *)cur,length);cur+=length;
            unsigned dims=get(4);
            size_t count=1;
            for(unsigned k=0;k<dims;k++) count*=get(8);
            unsigned type=get(4);
            size_t offset=get(8);
            params.emplace(key,W{base+header+offset,type,count});
        }
    }
    Vec project(const std::vector<unsigned char> &rgb,unsigned width,unsigned height,
                const std::function<bool()> &cancel){
        if(!width || !height || width%32 || height%32 || width>4608 || height>4608 ||
           width*height>144*1024 || rgb.size()!=size_t(width)*height*3)
            throw runtime_error("Invalid vision frame size.");
        auto check=[&]{if(cancel()) throw runtime_error("Stopped");checkPressure();};
        check();
        int pw=width/16,ph=height/16,n=pw*ph;
        Vec x(n*dim),patch(n*768),trig(n*head);
        auto pos=floats("v.position_embd.weight",48*48*dim);
        auto bias=floats("v.patch_embd.bias",dim);
        for(int i=0;i<n;i++){
            int px=(i/4%(pw/2))*2+i%2,py=(i/4/(pw/2))*2+(i/2)%2;
            for(int y=0;y<16;y++) for(int xx=0;xx<16;xx++) for(int c=0;c<3;c++)
                patch[i*768+c*256+y*16+xx]=rgb[((py*16+y)*width+px*16+xx)*3+c]/127.5f-1;
            for(int j=0;j<36;j++){
                float theta=(j<18?py:px)*powf(10000,-float(j%18)/18);
                trig[i*head+j]=cosf(theta); trig[i*head+j+36]=sinf(theta);
            }
            float fy=py*47.f/(ph-1),fx=px*47.f/(pw-1);
            int y=int(fy),xx=int(fx);
            auto p00=pos+(y*48+xx)*dim,p01=p00+(xx<47?dim:0);
            auto p10=p00+(y<47?48*dim:0),p11=p10+(xx<47?dim:0);
            float u=fx-xx,v=fy-y;
            for(int j=0;j<dim;j++)
                x[i*dim+j]=bias[j]+(p00[j]*(1-u)+p01[j]*u)*(1-v)+(p10[j]*(1-u)+p11[j]*u)*v;
        }
        // A still uses the same frame at both positions of the temporal patch.
        for(auto name:{"v.patch_embd.weight","v.patch_embd.weight.1"})
            mul(patch.data(),floats(name,768*dim),x.data(),n,768,dim,1);
        Vec a,b;
        for(int l=0;l<27;l++){
            check();
            string k="v.blk."+std::to_string(l)+".";
            norm(k+"ln1",x,a,n);
            linear(k+"attn_qkv",a,b,n,dim,dim*3);
            attend(b,a,trig,n);
            linear(k+"attn_out",a,x,n,dim,dim,true);
            norm(k+"ln2",x,a,n);
            linear(k+"ffn_up",a,b,n,dim,wide);
            gelu(b);
            linear(k+"ffn_down",b,x,n,wide,dim,true);
        }
        check();
        norm("v.post_ln",x,a,n);
        linear("mm.0",a,b,n/4,dim*4,dim*4);
        gelu(b);
        linear("mm.2",b,a,n/4,dim*4,2048);
        for(float v:a) if(!std::isfinite(v)) throw runtime_error("Invalid visual features.");
        return a;
    }
};
}
